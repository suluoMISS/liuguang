//! 测试专用小工具（只在 `cargo test` 里编译）。
//!
//! **为什么要有一个 `TempDir`**：测试若直接 `env::temp_dir().join(名字)`，跑完
//! 不删就在 `$TMPDIR` 里留一份。几千次之后 /tmp 的用户配额被吃满，任何需要写
//! 临时文件的进程都开始 `EDQUOT`——连 `bash` 都起不来，随后 `cargo test` 里一批
//! **毫不相干**的用例失败。测试必须自己收尾，而且最好不可能忘：交给 `Drop`。
//!
//! 名字里带进程号 + 进程内单调序号，所以同名用例之间也互不影响。

use std::path::{Path, PathBuf};

/// 独占的临时目录；`Drop` 时递归删除。
#[derive(Debug)]
pub(crate) struct TempDir(PathBuf);

impl TempDir {
    /// 建一个空的独占目录。`prefix` 会出现在目录名里，便于事后辨认是谁留的。
    pub(crate) fn new(prefix: &str) -> Self {
        static SEQ: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let seq = SEQ.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("{prefix}-{}-{seq}", std::process::id()));
        // 进程号会被复用、序号只在本进程内唯一，先清掉同名残留再建。
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).expect("建临时目录");
        Self(dir)
    }

    /// 目录路径（不带所有权）。
    pub(crate) fn path(&self) -> &Path {
        &self.0
    }
}

impl std::ops::Deref for TempDir {
    type Target = Path;

    fn deref(&self) -> &Self::Target {
        &self.0
    }
}

impl AsRef<Path> for TempDir {
    fn as_ref(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}
