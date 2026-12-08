// The Matrix library builds very deep async types; the default limit is too low.
#![recursion_limit = "512"]

pub mod api;
mod frb_generated;
