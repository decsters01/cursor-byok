//! Atomic JSON write with fsync + tolerant read on corruption (PR #193 patch 2).
use std::{
    io::Write,
    path::Path,
};

use serde::de::DeserializeOwned;

use crate::{Error, Result};

pub fn write_json_atomic<T: serde::Serialize>(path: &Path, value: &T) -> Result<()> {
    let directory = path.parent().ok_or_else(|| Error::Config("json path has no parent".into()))?;
    std::fs::create_dir_all(directory)?;
    let temporary = directory.join(format!(".{}.tmp", uuid::Uuid::new_v4()));
  let bytes = serde_json::to_vec_pretty(value)?;
    write_bytes_atomic(path, &temporary, &bytes)
}

fn write_bytes_atomic(path: &Path, temporary: &Path, bytes: &[u8]) -> Result<()> {
    {
        let mut file = std::fs::File::create(temporary)
            .map_err(|error| Error::Config(format!("create temporary json: {error}")))?;
        file.write_all(bytes)
            .map_err(|error| Error::Config(format!("write temporary json: {error}")))?;
        file.sync_all()
            .map_err(|error| Error::Config(format!("sync temporary json: {error}")))?;
    }
    #[cfg(windows)]
    if path.exists() {
        let _ = std::fs::remove_file(path);
    }
    std::fs::rename(temporary, path)
        .map_err(|error| Error::Config(format!("rename json: {error}")))?;
    Ok(())
}

/// Decode JSON or return `default` when the file is missing, empty, or corrupt (NUL/truncated).
pub fn read_json_lenient<T: DeserializeOwned + Default>(path: &Path) -> Result<T> {
    let Ok(bytes) = std::fs::read(path) else {
        return Ok(T::default());
    };
    if bytes.iter().all(|byte| *byte == 0) || bytes.is_empty() {
        return Ok(T::default());
    }
    match serde_json::from_slice::<T>(&bytes) {
        Ok(value) => Ok(value),
        Err(_) => Ok(T::default()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde::{Deserialize, Serialize};

    #[derive(Debug, Default, Serialize, Deserialize, PartialEq)]
    struct Doc {
        #[serde(default)]
        version: u32,
        #[serde(default)]
        label: String,
    }

  #[test]
    fn write_atomic_and_read_round_trip() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("usage.json");
        let doc = Doc {
            version: 1,
            label: "ok".into(),
        };
        write_json_atomic(&path, &doc).unwrap();
        let read: Doc = read_json_lenient(&path).unwrap();
        assert_eq!(read, doc);
    }

    #[test]
    fn read_heals_all_nul_file() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("usage.json");
        std::fs::write(&path, vec![0_u8; 64]).unwrap();
        assert_eq!(read_json_lenient::<Doc>(&path).unwrap(), Doc::default());
    }

    #[test]
    fn read_heals_invalid_json() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("usage.json");
        std::fs::write(&path, b"{not json").unwrap();
        assert_eq!(read_json_lenient::<Doc>(&path).unwrap(), Doc::default());
    }
}