uniffi::setup_scaffolding!();

mod shelf;

use std::path::Path;

#[uniffi::export]
pub fn core_greeting(name: String) -> String {
    format!("notch-core {}: hello, {}", env!("CARGO_PKG_VERSION"), name)
}

/// One path on the file shelf, and whether a file is still there.
#[derive(Debug, PartialEq, uniffi::Record)]
pub struct ShelfEntry {
    pub path: String,
    pub exists: bool,
}

#[derive(Debug, uniffi::Error)]
pub enum ShelfError {
    Io { message: String },
}

impl std::fmt::Display for ShelfError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ShelfError::Io { message } => write!(formatter, "shelf store: {message}"),
        }
    }
}

impl std::error::Error for ShelfError {}

impl From<std::io::Error> for ShelfError {
    fn from(error: std::io::Error) -> Self {
        ShelfError::Io { message: error.to_string() }
    }
}

fn entries(list: Vec<String>) -> Vec<ShelfEntry> {
    list.into_iter()
        .map(|path| {
            let exists = Path::new(&path).exists();
            ShelfEntry { path, exists }
        })
        .collect()
}

fn update(store: &str, change: impl FnOnce(Vec<String>) -> Vec<String>) -> Result<Vec<ShelfEntry>, ShelfError> {
    let store = Path::new(store);
    let list = change(shelf::load(store));
    shelf::save(store, &list)?;
    Ok(entries(list))
}

/// The shelf saved at `store` (one path per line), newest first. Each lookup touches the disk:
/// ponytail: a path on an unreachable network volume can stall this; move it off the main thread if that bites.
#[uniffi::export]
pub fn shelf_list(store: String) -> Vec<ShelfEntry> {
    entries(shelf::load(Path::new(&store)))
}

#[uniffi::export]
pub fn shelf_add(store: String, paths: Vec<String>) -> Result<Vec<ShelfEntry>, ShelfError> {
    update(&store, |list| shelf::add(list, paths))
}

#[uniffi::export]
pub fn shelf_remove(store: String, path: String) -> Result<Vec<ShelfEntry>, ShelfError> {
    update(&store, |list| shelf::remove(list, &path))
}

#[uniffi::export]
pub fn shelf_clear(store: String) -> Result<Vec<ShelfEntry>, ShelfError> {
    update(&store, |_| Vec::new())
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

    #[test]
    fn shelf_list_reports_exists() {
        let folder = std::env::temp_dir().join(format!("notch-core-lib-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let present = folder.join("present.txt");
        std::fs::write(&present, "x").unwrap();
        let store = folder.join("shelf.txt").to_string_lossy().into_owned();
        let missing = folder.join("gone.txt").to_string_lossy().into_owned();
        let present = present.to_string_lossy().into_owned();
        let listed = shelf_add(store.clone(), vec![present.clone(), missing.clone()]).unwrap();
        assert_eq!(listed, vec![
            ShelfEntry { path: present.clone(), exists: true },
            ShelfEntry { path: missing.clone(), exists: false },
        ]);
        assert_eq!(shelf_list(store.clone()), listed);
        assert_eq!(shelf_remove(store.clone(), present).unwrap().len(), 1);
        assert!(shelf_clear(store.clone()).unwrap().is_empty());
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn shelf_add_unwritable_store_returns_io_error() {
        // A folder can't be made under /dev/null, so saving fails.
        let result = shelf_add("/dev/null/notch/shelf.txt".into(), vec!["/a".into()]);
        assert!(matches!(result, Err(ShelfError::Io { .. })));
    }
}
