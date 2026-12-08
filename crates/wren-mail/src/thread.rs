//! Grouping mails into conversations.

use std::collections::HashMap;

use crate::types::{Address, MessageSummary, Thread};

/// Reply and forward marks in the languages we meet most.
const PREFIXES: &[&str] = &[
    "re", "fwd", "fw", "aw", "wg", "sv", "vs", "tr", "rv", "antw", "odp", "res", "enc", "回复",
    "答复", "回覆", "转发", "轉寄",
];

/// If `s` starts with a reply/forward mark ("Re:", "FW:", "Re[2]:", "AW:"),
/// returns what comes after it.
fn strip_one_prefix(s: &str) -> Option<&str> {
    let s = s.trim_start();
    let lower = s.to_lowercase();
    for p in PREFIXES {
        if !lower.starts_with(p) {
            continue;
        }
        // Lower-casing can change byte lengths for some letters; these
        // prefixes are ASCII or CJK, where it does not.
        let mut rest = s.get(p.len()..)?;
        // Optional counter: "Re[2]:" or "Re(3):".
        if let Some(open) = rest.chars().next().filter(|c| *c == '[' || *c == '(') {
            let close = if open == '[' { ']' } else { ')' };
            let end = rest.find(close)?;
            if !rest[1..end].chars().all(|c| c.is_ascii_digit()) {
                continue;
            }
            rest = &rest[end + 1..];
        }
        let rest = rest.trim_start();
        if let Some(after) = rest.strip_prefix(':').or_else(|| rest.strip_prefix('：')) {
            return Some(after);
        }
    }
    None
}

/// The subject without leading "Re:" / "Fwd:" marks and with tidy spaces.
/// Letter case is kept; compare with `to_lowercase()`.
pub(crate) fn normalize_subject(subject: &str) -> String {
    let mut s = subject;
    while let Some(rest) = strip_one_prefix(s) {
        s = rest;
    }
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// True when the subject starts with a reply or forward mark.
pub(crate) fn looks_like_reply(subject: &str) -> bool {
    strip_one_prefix(subject).is_some()
}

/// The conversation key for one mail, worked out from that mail alone.
///
/// A reply carries the first mail's id at the start of `References`, so that
/// id is the same for the whole conversation. Without it we fall back to
/// `In-Reply-To`, then the mail's own id, then the subject.
pub(crate) fn thread_key_for(
    message_id: &str,
    in_reply_to: Option<&str>,
    references: &[String],
    subject: &str,
) -> String {
    if let Some(root) = references.iter().find(|r| !r.is_empty()) {
        return format!("id:{root}");
    }
    if let Some(parent) = in_reply_to.filter(|p| !p.is_empty()) {
        return format!("id:{parent}");
    }
    if !message_id.is_empty() {
        return format!("id:{message_id}");
    }
    format!("subj:{}", normalize_subject(subject).to_lowercase())
}

struct Groups {
    parent: Vec<usize>,
}

impl Groups {
    fn new(n: usize) -> Self {
        Groups {
            parent: (0..n).collect(),
        }
    }
    fn find(&mut self, mut i: usize) -> usize {
        while self.parent[i] != i {
            self.parent[i] = self.parent[self.parent[i]];
            i = self.parent[i];
        }
        i
    }
    fn join(&mut self, a: usize, b: usize) {
        let (ra, rb) = (self.find(a), self.find(b));
        if ra != rb {
            // Keep the lower index as the root so results are stable.
            let (lo, hi) = if ra < rb { (ra, rb) } else { (rb, ra) };
            self.parent[hi] = lo;
        }
    }
}

/// Groups mails into conversations.
///
/// Mails are tied together through `Message-ID`, `In-Reply-To` and
/// `References`. A mail that has none of the reply headers but whose subject
/// starts with "Re:" / "Fwd:" (or that has no id at all) joins the
/// conversation with the same subject, once those marks are stripped. Two
/// unrelated mails that only share a subject like "Hello" stay apart.
///
/// Pass mails from **one folder**: `Thread::uids` are plain UIDs. The result
/// is sorted newest conversation first; `uids` inside a thread are oldest
/// first.
pub fn thread_messages(items: &[MessageSummary]) -> Vec<Thread> {
    let n = items.len();
    let mut groups = Groups::new(n);

    // Oldest first, so "the first mail with this id/subject" is the real start.
    let mut order: Vec<usize> = (0..n).collect();
    order.sort_by_key(|&i| (items[i].date, items[i].uid));

    // 1. Tie by ids.
    let mut by_id: HashMap<&str, usize> = HashMap::new();
    for &i in &order {
        let m = &items[i];
        let ids = std::iter::once(m.message_id.as_str())
            .chain(m.references.iter().map(String::as_str))
            .chain(m.in_reply_to.as_deref());
        for id in ids {
            if id.is_empty() {
                continue;
            }
            match by_id.get(id) {
                Some(&other) => groups.join(i, other),
                None => {
                    by_id.insert(id, i);
                }
            }
        }
    }

    // 2. Fall back to the subject for replies that lost their headers.
    let mut by_subject: HashMap<String, usize> = HashMap::new();
    for &i in &order {
        let m = &items[i];
        let key = normalize_subject(&m.subject).to_lowercase();
        if key.is_empty() {
            continue;
        }
        let no_reply_headers = m.references.is_empty()
            && m.in_reply_to.as_deref().unwrap_or("").is_empty();
        let may_fall_back =
            no_reply_headers && (looks_like_reply(&m.subject) || m.message_id.is_empty());
        match by_subject.get(&key) {
            Some(&other) if may_fall_back => groups.join(i, other),
            Some(_) => {}
            None => {
                by_subject.insert(key, i);
            }
        }
    }

    // 3. Build the threads.
    let mut members: HashMap<usize, Vec<usize>> = HashMap::new();
    for &i in &order {
        let root = groups.find(i);
        members.entry(root).or_default().push(i);
    }

    let mut threads: Vec<Thread> = members
        .into_values()
        .map(|idxs| {
            // `idxs` is already oldest first because `order` was.
            let first = &items[idxs[0]];
            let mut participants: Vec<Address> = Vec::new();
            for &i in &idxs {
                let from = &items[i].from;
                if from.email.is_empty() && from.name.is_empty() {
                    continue;
                }
                let known = participants.iter().any(|p| {
                    if from.email.is_empty() {
                        p.email.is_empty() && p.name == from.name
                    } else {
                        p.email.eq_ignore_ascii_case(&from.email)
                    }
                });
                if !known {
                    participants.push(from.clone());
                }
            }
            Thread {
                key: first.thread_key.clone(),
                subject: normalize_subject(&first.subject),
                uids: idxs.iter().map(|&i| items[i].uid).collect(),
                last_date: idxs.iter().map(|&i| items[i].date).max().unwrap_or(0),
                unread_count: idxs.iter().filter(|&&i| !items[i].seen).count() as u32,
                participants,
            }
        })
        .collect();

    threads.sort_by(|a, b| {
        b.last_date
            .cmp(&a.last_date)
            .then_with(|| b.uids.iter().max().cmp(&a.uids.iter().max()))
    });
    threads
}

#[cfg(test)]
mod tests {
    use super::*;

    #[allow(clippy::too_many_arguments)]
    fn mail(
        uid: u32,
        id: &str,
        irt: Option<&str>,
        refs: &[&str],
        from: &str,
        subject: &str,
        date: i64,
        seen: bool,
    ) -> MessageSummary {
        let references: Vec<String> = refs.iter().map(|s| s.to_string()).collect();
        MessageSummary {
            uid,
            message_id: id.to_string(),
            in_reply_to: irt.map(str::to_string),
            thread_key: thread_key_for(id, irt, &references, subject),
            references,
            from: Address::new("", from),
            subject: subject.to_string(),
            date,
            seen,
            ..Default::default()
        }
    }

    #[test]
    fn subjects_are_normalised() {
        let cases = [
            ("Re: Lunch", "Lunch"),
            ("RE: RE: Fwd: Lunch", "Lunch"),
            ("re:lunch", "lunch"),
            ("Fw:  Lunch   on  Friday ", "Lunch on Friday"),
            ("AW: WG: Mittagessen", "Mittagessen"),
            ("Re[2]: Lunch", "Lunch"),
            ("Re(3): Lunch", "Lunch"),
            ("SV: Lunch", "Lunch"),
            ("回复: 午饭", "午饭"),
            ("回复：午饭", "午饭"),
            ("Lunch", "Lunch"),
            ("Regarding lunch", "Regarding lunch"),
            ("Re-enable the build", "Re-enable the build"),
            ("Fwd", "Fwd"),
            ("Re[x]: odd", "Re[x]: odd"),
            ("", ""),
            ("Re:", ""),
        ];
        for (input, want) in cases {
            assert_eq!(normalize_subject(input), want, "{input:?}");
        }
        assert!(looks_like_reply("Re: x"));
        assert!(looks_like_reply("  FWD: x"));
        assert!(!looks_like_reply("Report: x"));
        assert!(!looks_like_reply("Regarding x"));
    }

    #[test]
    fn thread_key_prefers_the_root_id() {
        assert_eq!(
            thread_key_for("c@x", Some("b@x"), &["a@x".into(), "b@x".into()], "Re: Hi"),
            "id:a@x"
        );
        assert_eq!(thread_key_for("b@x", Some("a@x"), &[], "Re: Hi"), "id:a@x");
        assert_eq!(thread_key_for("a@x", None, &[], "Hi"), "id:a@x");
        assert_eq!(thread_key_for("", None, &[], "Re:  Hi  There"), "subj:hi there");
    }

    #[test]
    fn groups_by_references() {
        let items = vec![
            mail(1, "a@x", None, &[], "aina@example.test", "Plan", 100, true),
            mail(2, "b@x", Some("a@x"), &["a@x"], "ben@example.test", "Re: Plan", 200, true),
            mail(3, "z@x", None, &[], "cleo@example.test", "Other thing", 250, false),
            mail(
                4,
                "c@x",
                Some("b@x"),
                &["a@x", "b@x"],
                "AINA@example.test",
                "Re: Plan",
                300,
                false,
            ),
        ];
        let threads = thread_messages(&items);
        assert_eq!(threads.len(), 2);

        let plan = &threads[0];
        assert_eq!(plan.key, "id:a@x");
        assert_eq!(plan.subject, "Plan");
        assert_eq!(plan.uids, vec![1, 2, 4]);
        assert_eq!(plan.last_date, 300);
        assert_eq!(plan.unread_count, 1);
        // Same person twice (different letter case) is listed once.
        assert_eq!(
            plan.participants
                .iter()
                .map(|p| p.email.as_str())
                .collect::<Vec<_>>(),
            vec!["aina@example.test", "ben@example.test"]
        );

        assert_eq!(threads[1].uids, vec![3]);
        assert_eq!(threads[1].unread_count, 1);
        // Every mail of the thread carries the same per-mail key.
        assert!(items
            .iter()
            .filter(|m| plan.uids.contains(&m.uid))
            .all(|m| m.thread_key == plan.key));
    }

    #[test]
    fn works_when_the_middle_mail_is_missing() {
        // We only have the first and the third mail; References still links them.
        let items = vec![
            mail(9, "c@x", Some("b@x"), &["a@x", "b@x"], "aina@example.test", "Re: Plan", 300, true),
            mail(5, "a@x", None, &[], "aina@example.test", "Plan", 100, true),
        ];
        let threads = thread_messages(&items);
        assert_eq!(threads.len(), 1);
        assert_eq!(threads[0].uids, vec![5, 9]);
    }

    #[test]
    fn in_reply_to_alone_is_enough() {
        let items = vec![
            mail(1, "a@x", None, &[], "aina@example.test", "Plan", 100, true),
            mail(2, "b@x", Some("a@x"), &[], "ben@example.test", "Something else", 200, true),
        ];
        assert_eq!(thread_messages(&items).len(), 1);
    }

    #[test]
    fn falls_back_to_subject_for_replies_without_headers() {
        let items = vec![
            mail(1, "a@x", None, &[], "aina@example.test", "Lunch on Friday", 100, true),
            // A reply from a client that dropped the headers.
            mail(2, "b@y", None, &[], "ben@example.test", "RE: Lunch on  friday", 200, false),
            // No ids at all.
            mail(3, "", None, &[], "cleo@example.test", "Fwd: Lunch on Friday", 300, false),
        ];
        let threads = thread_messages(&items);
        assert_eq!(threads.len(), 1, "{threads:#?}");
        assert_eq!(threads[0].uids, vec![1, 2, 3]);
        assert_eq!(threads[0].subject, "Lunch on Friday");
        assert_eq!(threads[0].unread_count, 2);
        assert_eq!(threads[0].participants.len(), 3);
    }

    #[test]
    fn same_subject_alone_does_not_merge() {
        let items = vec![
            mail(1, "a@x", None, &[], "aina@example.test", "Hello", 100, true),
            mail(2, "b@y", None, &[], "ben@example.test", "Hello", 200, true),
        ];
        assert_eq!(thread_messages(&items).len(), 2);
    }

    #[test]
    fn newest_thread_comes_first_and_empty_is_fine() {
        assert!(thread_messages(&[]).is_empty());
        let items = vec![
            mail(1, "a@x", None, &[], "aina@example.test", "Old", 100, true),
            mail(2, "b@x", None, &[], "ben@example.test", "New", 900, true),
            mail(3, "c@x", None, &[], "cleo@example.test", "Middle", 500, true),
        ];
        let subjects: Vec<String> = thread_messages(&items)
            .into_iter()
            .map(|t| t.subject)
            .collect();
        assert_eq!(subjects, vec!["New", "Middle", "Old"]);
    }
}
