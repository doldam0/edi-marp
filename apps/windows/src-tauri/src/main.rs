#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
use base64::{engine::general_purpose::STANDARD, Engine};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    process::Command,
    sync::Mutex,
};
use tauri::State;

type Result<T> = std::result::Result<T, String>;
type Root = Mutex<Option<PathBuf>>;
fn err(e: impl std::fmt::Display) -> String {
    e.to_string()
}

fn workspace(state: &Root) -> Result<PathBuf> {
    state
        .lock()
        .map_err(err)?
        .clone()
        .ok_or("Open a workspace first".into())
}

// Only expose regular, editor-supported files below the directory the user picked.
fn resolve(root: &Path, relative: &str) -> Result<PathBuf> {
    let mut path = root.to_owned();
    for part in relative.split('/') {
        if part.is_empty()
            || part.starts_with('.')
            || part.ends_with([' ', '.'])
            || part.contains([':', '\\', '\0'])
        {
            return Err("Invalid workspace path".into());
        }
        path.push(part);
        if path.try_exists().map_err(err)? {
            let real = path.canonicalize().map_err(err)?;
            if !real.starts_with(root) || path.is_symlink() {
                return Err("Outside workspace".into());
            }
        }
    }
    Ok(path)
}

#[derive(serde::Serialize)]
struct Folder {
    name: String,
    files: Vec<String>,
    dirs: Vec<String>,
}

fn scan(root: &Path, dir: &Path, folder: &mut Folder) -> Result<()> {
    for entry in fs::read_dir(dir).map_err(err)? {
        let entry = entry.map_err(err)?;
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.')
            || matches!(
                name.as_str(),
                "node_modules" | "target" | "build" | "dist" | "out" | "DerivedData"
            )
        {
            continue;
        }
        let path = entry.path();
        let kind = entry.file_type().map_err(err)?;
        let id = path
            .strip_prefix(root)
            .map_err(err)?
            .to_string_lossy()
            .replace('\\', "/");
        if kind.is_dir() && path.canonicalize().map_err(err)? == path {
            folder.dirs.push(id);
            scan(root, &path, folder)?;
        } else if kind.is_file() {
            folder.files.push(id);
        }
    }
    Ok(())
}

#[tauri::command]
async fn choose_folder(state: State<'_, Root>) -> Result<Option<Folder>> {
    let Some(dir) = rfd::AsyncFileDialog::new().pick_folder().await else {
        return Ok(None);
    };
    let root = dir.path().canonicalize().map_err(err)?;
    let mut folder = Folder {
        name: dir
            .path()
            .file_name()
            .unwrap_or_default()
            .to_string_lossy()
            .into_owned(),
        files: vec![],
        dirs: vec![],
    };
    scan(&root, &root, &mut folder)?;
    *state.lock().map_err(err)? = Some(root);
    Ok(Some(folder))
}

#[tauri::command]
async fn read_file(state: State<'_, Root>, path: String) -> Result<String> {
    let file = resolve(&workspace(&state)?, &path)?;
    Ok(STANDARD.encode(fs::read(file).map_err(err)?))
}

fn write_bytes(path: &Path, data: &[u8], create: bool) -> Result<()> {
    let parent = path.parent().ok_or("Invalid path")?;
    fs::create_dir_all(parent).map_err(err)?;
    let mut tmp = tempfile::NamedTempFile::new_in(parent).map_err(err)?;
    tmp.write_all(data).map_err(err)?;
    if create {
        tmp.persist_noclobber(path).map_err(err)?;
    } else {
        tmp.persist(path).map_err(err)?;
    }
    Ok(())
}

#[tauri::command]
async fn write_file(
    state: State<'_, Root>,
    path: String,
    data: String,
    create: bool,
) -> Result<()> {
    let file = resolve(&workspace(&state)?, &path)?;
    write_bytes(&file, &STANDARD.decode(data).map_err(err)?, create)
}

#[tauri::command]
async fn move_file(state: State<'_, Root>, from: String, to: String) -> Result<()> {
    let root = workspace(&state)?;
    let source = resolve(&root, &from)?;
    let target = resolve(&root, &to)?;
    if !source.is_file() || target.try_exists().map_err(err)? {
        return Err("Destination already exists or invalid source".into());
    }
    fs::rename(source, target).map_err(err)
}

#[tauri::command]
async fn download(name: String, data: String) -> Result<()> {
    let name = Path::new(&name)
        .file_name()
        .ok_or("Invalid filename")?
        .to_string_lossy()
        .into_owned();
    if let Some(out) = rfd::AsyncFileDialog::new()
        .set_file_name(name)
        .save_file()
        .await
    {
        write_bytes(out.path(), &STANDARD.decode(data).map_err(err)?, false)?;
    }
    Ok(())
}

fn marp() -> Command {
    #[cfg(windows)]
    if let Some(dir) = std::env::var_os("APPDATA") {
        let script = PathBuf::from(dir).join("npm/node_modules/@marp-team/marp-cli/marp-cli.js");
        if script.is_file() {
            let mut cmd = Command::new("node.exe");
            cmd.arg(script);
            return cmd;
        }
    }
    Command::new("marp")
}

#[tauri::command]
async fn pdf(source: String, themes: Vec<String>) -> Result<()> {
    let Some(out) = rfd::AsyncFileDialog::new()
        .add_filter("PDF", &["pdf"])
        .set_file_name("slides.pdf")
        .save_file()
        .await
    else {
        return Ok(());
    };
    // Source contains embedded workspace assets. No local file access for Chromium.
    let tmp = tempfile::tempdir().map_err(err)?;
    let input = tmp.path().join("slides.md");
    fs::write(&input, source).map_err(err)?;
    let output = tmp.path().join("slides.pdf");
    let mut cmd = marp();
    cmd.current_dir(tmp.path())
        .arg(&input)
        .args(["--pdf", "--no-config-file", "-o"])
        .arg(&output);
    if !themes.is_empty() {
        cmd.arg("--theme-set");
        for (index, css) in themes.iter().enumerate() {
            let theme = tmp.path().join(format!("theme-{index}.css"));
            fs::write(&theme, css).map_err(err)?;
            cmd.arg(theme);
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x08000000);
    }
    let result = cmd
        .output()
        .map_err(|e| format!("Marp CLI and Chrome/Edge required: {e}"))?;
    if !result.status.success() {
        return Err(String::from_utf8_lossy(&result.stderr).into_owned());
    }
    write_bytes(out.path(), &fs::read(output).map_err(err)?, false)
}

#[cfg(feature = "smoke")]
#[tauri::command]
fn smoke_result(app: tauri::AppHandle, report: String) {
    let output = std::env::var_os("EDIMARP_SMOKE_REPORT").expect("missing report location");
    fs::write(output, &report).expect("cannot write test result");
    app.exit(if report == "ok" { 0 } else { 1 });
}

fn main() {
    let builder = tauri::Builder::default()
        .manage(Root::default())
        .invoke_handler(tauri::generate_handler![
            choose_folder,
            read_file,
            write_file,
            move_file,
            download,
            pdf
        ]);
    #[cfg(feature = "smoke")]
    let builder = builder.invoke_handler(tauri::generate_handler![smoke_result]);
    builder
        .run(tauri::generate_context!())
        .expect("EdiMarp startup failed");
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn workspace_boundaries_and_collisions() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path().canonicalize().unwrap();
        for invalid in [
            "../other.md",
            "/root",
            "C:/other.md",
            "a\\b",
            "a/.git/config",
            "file.md:stream",
        ] {
            assert!(resolve(&root, invalid).is_err());
        }
        let path = resolve(&root, "분석/deck.md").unwrap();
        write_bytes(&path, b"first", true).unwrap();
        assert!(write_bytes(&path, b"duplicate", true).is_err());
        assert_eq!(fs::read(&path).unwrap(), b"first");
        write_bytes(&path, b"edit", false).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"edit");
    }
}
