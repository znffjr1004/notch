uniffi::setup_scaffolding!();

#[uniffi::export]
pub fn core_greeting(name: String) -> String {
    format!("notch-core {}: hello, {}", env!("CARGO_PKG_VERSION"), name)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn core_greeting_with_korean_name_keeps_utf8() {
        assert_eq!(
            core_greeting("노치 🎵".into()),
            format!("notch-core {}: hello, 노치 🎵", env!("CARGO_PKG_VERSION"))
        );
    }

    #[test]
    fn core_greeting_with_empty_name_keeps_trailing_space() {
        assert!(core_greeting(String::new()).ends_with("hello, "));
    }
}
