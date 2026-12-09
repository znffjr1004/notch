//! 파일 선반의 목록: 노치에 떨어뜨린 경로를 최신순으로, 텍스트 파일에 한 줄에 하나씩 둔다.

use std::fs;
use std::io;
use std::path::Path;

/// ponytail: 고정 상한. 더 달라는 요청이 있으면 설정으로 만든다.
pub const MAX_ITEMS: usize = 50;

/// `added`를 주어진 순서대로 중복 없이 맨 앞에 넣는다. 빈 경로와 개행이 든 경로(저장소는
/// 한 줄에 경로 하나)는 버리고, 최신 `MAX_ITEMS`개만 유지한다.
pub fn add(list: Vec<String>, added: Vec<String>) -> Vec<String> {
    let mut front: Vec<String> = Vec::new();
    for path in added {
        if path.is_empty() || path.contains('\n') || front.contains(&path) {
            continue;
        }
        front.push(path);
    }
    let rest: Vec<String> = list.into_iter().filter(|path| !front.contains(path)).collect();
    front.extend(rest);
    front.truncate(MAX_ITEMS);
    front
}

pub fn remove(list: Vec<String>, path: &str) -> Vec<String> {
    list.into_iter().filter(|item| item != path).collect()
}

/// 저장소의 텍스트를 읽는다. 빈 줄은 건너뛴다.
pub fn parse(text: &str) -> Vec<String> {
    text.lines().filter(|line| !line.is_empty()).map(str::to_owned).collect()
}

pub fn serialize(list: &[String]) -> String {
    list.join("\n")
}

/// 저장된 목록. 저장소가 아직 없거나 읽을 수 없으면 비어 있다.
pub fn load(store: &Path) -> Vec<String> {
    fs::read_to_string(store).map(|text| parse(&text)).unwrap_or_default()
}

/// 저장소 옆에 쓰고 그 위로 이름을 바꿔, 쓰는 도중 크래시가 나도 이전 목록이 남는다.
pub fn save(store: &Path, list: &[String]) -> io::Result<()> {
    if let Some(folder) = store.parent() {
        fs::create_dir_all(folder)?;
    }
    let temporary = store.with_extension("tmp");
    fs::write(&temporary, serialize(list))?;
    fs::rename(&temporary, store)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    fn strings(items: &[&str]) -> Vec<String> {
        items.iter().map(|item| item.to_string()).collect()
    }

    /// 시스템 임시 폴더 아래 전용 폴더. 호출자가 다시 지운다.
    fn scratch(name: &str) -> PathBuf {
        std::env::temp_dir().join(format!("notch-core-shelf-{}-{}", name, std::process::id()))
    }

    #[test]
    fn add_to_empty_keeps_order() {
        assert_eq!(add(vec![], strings(&["/a", "/b"])), strings(&["/a", "/b"]));
    }

    #[test]
    fn add_existing_moves_to_front() {
        assert_eq!(add(strings(&["/b", "/a"]), strings(&["/a"])), strings(&["/a", "/b"]));
    }

    #[test]
    fn add_duplicates_in_batch_keeps_first() {
        assert_eq!(add(vec![], strings(&["/a", "/a"])), strings(&["/a"]));
    }

    #[test]
    fn add_over_cap_drops_oldest() {
        let full: Vec<String> = (0..MAX_ITEMS).map(|index| format!("/old{index}")).collect();
        let result = add(full, strings(&["/new"]));
        assert_eq!(result.len(), MAX_ITEMS);
        assert_eq!(result[0], "/new");
        assert!(!result.contains(&format!("/old{}", MAX_ITEMS - 1)));
    }

    #[test]
    fn add_empty_or_newline_dropped() {
        assert!(add(vec![], strings(&["", "/a\nb"])).is_empty());
    }

    #[test]
    fn remove_present_removes() {
        assert_eq!(remove(strings(&["/a", "/b"]), "/a"), strings(&["/b"]));
    }

    #[test]
    fn remove_absent_unchanged() {
        assert_eq!(remove(strings(&["/a"]), "/z"), strings(&["/a"]));
    }

    #[test]
    fn parse_skips_blank_lines() {
        assert_eq!(parse("/a\n\n/b\n"), strings(&["/a", "/b"]));
    }

    #[test]
    fn save_load_round_trip() {
        let folder = scratch("roundtrip");
        let store = folder.join("nested").join("shelf.txt");
        let list = strings(&["/a b/c.pdf", "/노치/파일.png"]);
        save(&store, &list).unwrap();
        assert_eq!(load(&store), list);
        fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn load_missing_file_empty() {
        assert!(load(&scratch("missing").join("shelf.txt")).is_empty());
    }
}
