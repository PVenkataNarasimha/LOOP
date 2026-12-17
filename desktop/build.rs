//! Gives LOOP.exe its infinity icon, drawn by the same code as the window's
//! (`src/mark.rs`), so there is no image file to keep in step. The icon is
//! compiled with the Windows SDK's rc.exe and handed to the MSVC linker.
mod mark {
    include!("src/mark.rs");
}

use std::path::{Path, PathBuf};
use std::process::Command;

fn main() {
    println!("cargo:rerun-if-changed=src/mark.rs");
    println!("cargo:rerun-if-changed=build.rs");
    let target = std::env::var("TARGET").unwrap_or_default();
    if !target.contains("windows-msvc") {
        return;
    }
    let out = PathBuf::from(std::env::var("OUT_DIR").unwrap());
    let ico = out.join("loop.ico");
    std::fs::write(&ico, mark::ico()).unwrap();
    let rc = out.join("loop.rc");
    let path = ico.display().to_string().replace('\\', "\\\\");
    // Version details: Windows shows "LOOP" (not the file name) in the
    // media flyout, Task Manager and the file's properties.
    let v = env!("CARGO_PKG_VERSION");
    let nums = v.replace('.', ",") + ",0";
    let info = format!(
        r#"1 ICON "{path}"
1 VERSIONINFO
FILEVERSION {nums}
PRODUCTVERSION {nums}
FILEOS 0x40004
FILETYPE 0x1
BEGIN
  BLOCK "StringFileInfo"
  BEGIN
    BLOCK "040904B0"
    BEGIN
      VALUE "CompanyName", "LOOP"
      VALUE "FileDescription", "LOOP"
      VALUE "FileVersion", "{v}"
      VALUE "InternalName", "LOOP"
      VALUE "LegalCopyright", "GPL-2.0-only"
      VALUE "OriginalFilename", "LOOP.exe"
      VALUE "ProductName", "LOOP"
      VALUE "ProductVersion", "{v}"
    END
  END
  BLOCK "VarFileInfo"
  BEGIN
    VALUE "Translation", 0x409, 1200
  END
END
"#
    );
    std::fs::write(&rc, info).unwrap();
    let Some(tool) = rc_exe() else {
        println!("cargo:warning=rc.exe (Windows SDK) not found: LOOP.exe gets no icon");
        return;
    };
    let res = out.join("loop.res");
    let ok = Command::new(&tool).arg("/nologo").arg("/fo").arg(&res).arg(&rc).status().is_ok_and(|s| s.success());
    if ok {
        println!("cargo:rustc-link-arg-bins={}", res.display());
    } else {
        println!("cargo:warning=rc.exe failed: LOOP.exe gets no icon");
    }
}

/// rc.exe from $RC, PATH or the newest Windows 10/11 SDK.
fn rc_exe() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("RC") {
        return Some(p.into());
    }
    if Command::new("rc.exe").arg("/?").output().is_ok_and(|o| o.status.success()) {
        return Some("rc.exe".into());
    }
    let pf = std::env::var("ProgramFiles(x86)").unwrap_or_else(|_| "C:\\Program Files (x86)".into());
    let bin = Path::new(&pf).join("Windows Kits").join("10").join("bin");
    let mut versions: Vec<PathBuf> = std::fs::read_dir(&bin).ok()?.flatten().map(|e| e.path()).filter(|p| p.join("x64").join("rc.exe").exists()).collect();
    versions.sort();
    versions.pop().map(|v| v.join("x64").join("rc.exe"))
}
