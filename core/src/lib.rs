uniffi::setup_scaffolding!();

mod shelf;

use std::path::Path;

/// 파일 선반의 경로 하나와, 파일이 아직 있는지 여부.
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

/// `store`에 저장된 선반(한 줄에 경로 하나), 최신순. 조회할 때마다 디스크에 닿는다:
/// ponytail: 연결할 수 없는 네트워크 볼륨의 경로는 이를 멈추게 할 수 있다. 문제가 되면 메인 스레드 밖으로 옮긴다.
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
        // /dev/null 아래에는 폴더를 만들 수 없으므로 저장이 실패한다.
        let result = shelf_add("/dev/null/notch/shelf.txt".into(), vec!["/a".into()]);
        assert!(matches!(result, Err(ShelfError::Io { .. })));
    }
}
