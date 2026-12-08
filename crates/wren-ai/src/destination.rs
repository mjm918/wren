//! Tells the app where chat text is sent, so it can be honest with people.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

use url::{Host, Url};

use crate::types::{AiConfig, Destination};

/// Says whether the chat server is on this computer or private network.
///
/// "Local" means: `localhost`, a loopback address, a private or link-local
/// address, or a `.local` / `.localhost` name. Everything else counts as
/// "leaves the network", also when we cannot read the address.
pub fn describe_destination(config: &AiConfig) -> Destination {
    describe_url(&config.base_url)
}

pub(crate) fn describe_url(base_url: &str) -> Destination {
    let Ok(url) = Url::parse(base_url.trim()) else {
        return Destination {
            is_local: false,
            host: String::new(),
        };
    };
    match url.host() {
        Some(Host::Domain(name)) => {
            let name = name.trim_end_matches('.').to_ascii_lowercase();
            let is_local =
                name == "localhost" || name.ends_with(".localhost") || name.ends_with(".local");
            Destination {
                is_local,
                host: name,
            }
        }
        Some(Host::Ipv4(ip)) => Destination {
            is_local: is_local_v4(ip),
            host: ip.to_string(),
        },
        Some(Host::Ipv6(ip)) => Destination {
            is_local: is_local_ip(IpAddr::V6(ip)),
            host: ip.to_string(),
        },
        None => Destination {
            is_local: false,
            host: String::new(),
        },
    }
}

fn is_local_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_local_v4(v4),
        IpAddr::V6(v6) => match v6.to_ipv4_mapped() {
            Some(v4) => is_local_v4(v4),
            None => is_local_v6(v6),
        },
    }
}

fn is_local_v4(ip: Ipv4Addr) -> bool {
    ip.is_loopback() || ip.is_private() || ip.is_link_local() || ip.is_unspecified()
}

fn is_local_v6(ip: Ipv6Addr) -> bool {
    let first = ip.segments()[0];
    ip.is_loopback()
        || ip.is_unspecified()
        // fc00::/7, unique local addresses
        || (first & 0xfe00) == 0xfc00
        // fe80::/10, link-local addresses
        || (first & 0xffc0) == 0xfe80
}

#[cfg(test)]
mod tests {
    use super::*;

    fn local(url: &str) -> bool {
        describe_url(url).is_local
    }

    #[test]
    fn local_addresses() {
        for url in [
            "http://localhost:11434/v1",
            "http://LOCALHOST:1234/v1",
            "http://127.0.0.1:8080/v1",
            "http://127.8.9.1/v1",
            "http://[::1]:11434/v1",
            "http://10.0.0.5/v1",
            "http://172.16.4.4/v1",
            "http://172.31.255.255/v1",
            "http://192.168.1.20:8000/v1",
            "http://169.254.10.10/v1",
            "http://0.0.0.0:11434/v1",
            "http://[fd12:3456::1]/v1",
            "http://[fe80::1]/v1",
            "http://[::ffff:192.168.1.9]/v1",
            "http://studio.local:11434/v1",
            "http://ollama.localhost/v1",
        ] {
            assert!(local(url), "{url} should be local");
        }
    }

    #[test]
    fn remote_addresses() {
        for url in [
            "https://api.openai.com/v1",
            "https://openrouter.ai/api/v1",
            "http://8.8.8.8/v1",
            "http://172.32.0.1/v1",
            "http://192.169.1.1/v1",
            "http://100.64.0.1/v1",
            "http://[2001:4860:4860::8888]/v1",
            "http://[::ffff:8.8.8.8]/v1",
            "https://localhost.example.com/v1",
            "https://notlocal.com/v1",
            "http://my-nas:11434/v1",
        ] {
            assert!(!local(url), "{url} should not be local");
        }
    }

    #[test]
    fn host_is_reported_without_port() {
        assert_eq!(
            describe_url("https://api.groq.com/openai/v1").host,
            "api.groq.com"
        );
        assert_eq!(describe_url("http://localhost:11434/v1").host, "localhost");
        assert_eq!(describe_url("http://[::1]:11434/v1").host, "::1");
        assert_eq!(
            describe_url("http://192.168.1.20:8000/v1").host,
            "192.168.1.20"
        );
    }

    #[test]
    fn broken_address_is_not_local() {
        let d = describe_url("not a url");
        assert!(!d.is_local);
        assert_eq!(d.host, "");
        assert!(!describe_url("").is_local);
        assert!(!describe_url("file:///tmp/x").is_local);
    }
}
