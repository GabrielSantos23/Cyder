#![windows_subsystem = "windows"]

use std::env;
use std::ffi::c_void;
use std::fs::{self, File};
use std::io::{Cursor, Read, Seek, SeekFrom};
use std::path::{Component, Path, PathBuf};
use std::process::{self, Command};

use sha2::{Digest, Sha256};

const BUNDLE_MAGIC: &[u8; 8] = b"PLYBND01";
const TRAILER_MAGIC: &[u8; 8] = b"POLYSFX1";
const TRAILER_LEN: u64 = 56;
const WAIT_OBJECT_0: u32 = 0x0000_0000;
const WAIT_ABANDONED: u32 = 0x0000_0080;
const SYNCHRONIZE: u32 = 0x0010_0000;
const MB_OK: u32 = 0x0000_0000;
const MB_ICONERROR: u32 = 0x0000_0010;

#[link(name = "user32")]
extern "system" {
    fn MessageBoxW(
        hwnd: *mut c_void,
        text: *const u16,
        caption: *const u16,
        utype: u32,
    ) -> i32;
}

#[link(name = "kernel32")]
extern "system" {
    fn CreateMutexW(
        lp_mutex_attributes: *mut c_void,
        b_initial_owner: i32,
        lp_name: *const u16,
    ) -> *mut c_void;
    fn OpenProcess(
        dw_desired_access: u32,
        b_inherit_handle: i32,
        dw_process_id: u32,
    ) -> *mut c_void;
    fn WaitForSingleObject(h_handle: *mut c_void, dw_milliseconds: u32) -> u32;
    fn ReleaseMutex(h_mutex: *mut c_void) -> i32;
    fn CloseHandle(h_object: *mut c_void) -> i32;
}

fn to_wide_null(s: &str) -> Vec<u16> {
    s.encode_utf16().chain(std::iter::once(0)).collect()
}

fn show_error(msg: &str) {
    let text = to_wide_null(msg);
    let caption = to_wide_null("Waveform");
    unsafe {
        MessageBoxW(
            std::ptr::null_mut(),
            text.as_ptr(),
            caption.as_ptr(),
            MB_OK | MB_ICONERROR,
        );
    }
}

struct ExtractLock {
    handle: *mut c_void,
    locked: bool,
}

impl ExtractLock {
    fn acquire() -> Self {
        let name = to_wide_null(r"Local\CyderSingleExeExtract");
        let handle = unsafe { CreateMutexW(std::ptr::null_mut(), 0, name.as_ptr()) };
        if handle.is_null() {
            return Self {
                handle: std::ptr::null_mut(),
                locked: false,
            };
        }
        let res = unsafe { WaitForSingleObject(handle, 30_000) };
        let locked = res == WAIT_OBJECT_0 || res == WAIT_ABANDONED;
        Self { handle, locked }
    }
}

impl Drop for ExtractLock {
    fn drop(&mut self) {
        if !self.handle.is_null() {
            if self.locked {
                unsafe {
                    ReleaseMutex(self.handle);
                }
            }
            unsafe {
                CloseHandle(self.handle);
            }
        }
    }
}

fn hex_lower(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

fn app_data_root() -> PathBuf {
    if let Some(local) = env::var_os("LOCALAPPDATA") {
        if !local.is_empty() {
            return PathBuf::from(local).join("Cyder");
        }
    }
    env::temp_dir().join("Cyder")
}

fn runtime_cache_root() -> PathBuf {
    app_data_root().join("runtime")
}

fn is_ephemeral_launcher_path(path: &Path) -> bool {
    let norm = path.to_string_lossy().replace('/', "\\").to_ascii_lowercase();
    if norm.is_empty() {
        return true;
    }
    norm.contains("\\ota_update\\")
        || norm.contains("\\cyder\\runtime\\v-")
        || norm.contains("\\appdata\\local\\temp\\")
        || norm.ends_with("\\runtime\\cyder.exe")
}

fn persist_stable_launcher_path(exe_path: &Path) {
    if is_ephemeral_launcher_path(exe_path) {
        return;
    }
    let Some(path_str) = exe_path.to_str() else {
        return;
    };
    let root = app_data_root();
    if fs::create_dir_all(&root).is_err() {
        return;
    }
    let marker = root.join("launcher.path");
    let tmp = root.join(format!("launcher.path.tmp-{}", process::id()));
    if fs::write(&tmp, path_str.as_bytes()).is_ok() {
        if fs::rename(&tmp, &marker).is_err() {
            let _ = fs::write(&marker, path_str.as_bytes());
            let _ = fs::remove_file(&tmp);
        }
    }
}

fn is_ready(target_dir: &Path, full_hex: &str) -> bool {
    let Ok(marker) = fs::read_to_string(target_dir.join(".ready")) else {
        return false;
    };
    if marker.trim() != full_hex {
        return false;
    }
    target_dir.join("cyder.exe").is_file()
        && target_dir.join("poly_core.dll").is_file()
        && target_dir.join("flutter_windows.dll").is_file()
        && target_dir
            .join("data")
            .join("flutter_assets")
            .join("FontManifest.json")
            .is_file()
}

fn safe_join_rel(base: &Path, rel: &str) -> Result<PathBuf, &'static str> {
    if rel.is_empty() || rel.contains(':') || rel.starts_with('/') || rel.starts_with('\\') {
        return Err("caminho inválido no arquivo");
    }
    let mut out = base.to_path_buf();
    for seg in rel.split('/') {
        if seg.is_empty() || seg == "." || seg == ".." || seg.contains('\\') {
            return Err("segmento de caminho inválido no arquivo");
        }
        let candidate = Path::new(seg);
        let mut comps = candidate.components();
        match (comps.next(), comps.next()) {
            (Some(Component::Normal(_)), None) => out.push(seg),
            _ => return Err("componente de caminho inválido no arquivo"),
        }
    }
    Ok(out)
}

fn read_u32_le(r: &mut dyn Read) -> Result<u32, std::io::Error> {
    let mut buf = [0u8; 4];
    r.read_exact(&mut buf)?;
    Ok(u32::from_le_bytes(buf))
}

fn read_u64_le(r: &mut dyn Read) -> Result<u64, std::io::Error> {
    let mut buf = [0u8; 8];
    r.read_exact(&mut buf)?;
    Ok(u64::from_le_bytes(buf))
}

fn extract_runtime(
    exe_path: &Path,
    payload_offset: u64,
    payload_len: u64,
    expected_sha256: &[u8; 32],
    full_hex: &str,
    build_id: &str,
    cache_root: &Path,
    target_dir: &Path,
) -> Result<(), String> {
    let mut f = File::open(exe_path).map_err(|e| format!("Não foi possível abrir o exe: {e}"))?;
    f.seek(SeekFrom::Start(payload_offset))
        .map_err(|e| format!("Erro ao ler a posição dos dados: {e}"))?;

    let payload_usize: usize = payload_len
        .try_into()
        .map_err(|_| "Arquivo embutido grande demais".to_string())?;
    let mut compressed = vec![0u8; payload_usize];
    f.read_exact(&mut compressed).map_err(|_| {
        "O arquivo cyder.exe foi baixado pela metade ou está corrompido. Baixe-o novamente."
            .to_string()
    })?;

    let actual_sha: [u8; 32] = Sha256::digest(&compressed).into();
    if &actual_sha != expected_sha256 {
        return Err(
            "O arquivo cyder.exe foi baixado pela metade ou está corrompido. Baixe-o novamente."
                .to_string(),
        );
    }

    let raw = zstd::stream::decode_all(Cursor::new(&compressed))
        .map_err(|e| format!("Não foi possível extrair os dados embutidos: {e}"))?;
    drop(compressed);

    let mut cur = Cursor::new(&raw);
    let mut magic = [0u8; 8];
    cur.read_exact(&mut magic)
        .map_err(|e| format!("Cabeçalho do arquivo corrompido: {e}"))?;
    if &magic != BUNDLE_MAGIC {
        return Err("Formato desconhecido do arquivo embutido do Waveform.".to_string());
    }

    let file_count = read_u32_le(&mut cur)
        .map_err(|e| format!("Contador de arquivos corrompido: {e}"))?;

    let tmp_dir = cache_root.join(format!("v-{build_id}.tmp-{}", process::id()));
    if tmp_dir.exists() {
        let _ = fs::remove_dir_all(&tmp_dir);
    }
    fs::create_dir_all(&tmp_dir)
        .map_err(|e| format!("Não foi possível criar a pasta de extração: {e}"))?;

    for _ in 0..file_count {
        let path_len = read_u32_le(&mut cur)
            .map_err(|e| format!("Tamanho do caminho corrompido: {e}"))?;
        let mut path_buf = vec![0u8; path_len as usize];
        cur.read_exact(&mut path_buf)
            .map_err(|e| format!("Nome de arquivo corrompido: {e}"))?;
        let rel_str =
            std::str::from_utf8(&path_buf).map_err(|_| "Codificação de caminho inválida".to_string())?;
        let dst_path = safe_join_rel(&tmp_dir, rel_str).map_err(|s| s.to_string())?;

        let data_len = read_u64_le(&mut cur)
            .map_err(|e| format!("Tamanho de arquivo corrompido: {e}"))?;
        let pos = cur.position() as usize;
        let end = pos
            .checked_add(data_len as usize)
            .ok_or_else(|| "Fora dos limites do arquivo".to_string())?;
        if end > raw.len() {
            return Err("Fim inesperado do arquivo embutido.".to_string());
        }

        if let Some(parent) = dst_path.parent() {
            fs::create_dir_all(parent)
                .map_err(|e| format!("Não foi possível criar o diretório {}: {e}", parent.display()))?;
        }
        fs::write(&dst_path, &raw[pos..end])
            .map_err(|e| format!("Não foi possível gravar {}: {e}", dst_path.display()))?;
        cur.set_position(end as u64);
    }

    fs::write(tmp_dir.join(".ready"), full_hex)
        .map_err(|e| format!("Não foi possível gravar o marcador de conclusão: {e}"))?;

    if target_dir.exists() {
        let _ = fs::remove_dir_all(target_dir);
    }
    if fs::rename(&tmp_dir, target_dir).is_err() {
        let _ = fs::remove_dir_all(&tmp_dir);
        if !is_ready(target_dir, full_hex) {
            return Err("Não foi possível finalizar a pasta de execução do Waveform.".to_string());
        }
    }

    Ok(())
}

fn wait_for_previous_process() {
    if let Ok(raw) = env::var("POLY_WAIT_PID") {
        if let Ok(wait_pid) = raw.trim().parse::<u32>() {
            if wait_pid > 0 && wait_pid != process::id() {
                unsafe {
                    let handle = OpenProcess(SYNCHRONIZE, 0, wait_pid);
                    if !handle.is_null() {
                        WaitForSingleObject(handle, 15_000);
                        CloseHandle(handle);
                    }
                }
            }
        }
    }
}

fn append_path_suffix(path: &Path, suffix: &str) -> PathBuf {
    let mut os = path.as_os_str().to_os_string();
    os.push(suffix);
    PathBuf::from(os)
}

fn cleanup_updater_artifacts(exe_path: &Path) {
    let _ = fs::remove_file(append_path_suffix(exe_path, ".poly-old"));
    let _ = fs::remove_file(append_path_suffix(exe_path, ".poly-new"));
    // Left by the updaters of Cyder 0.14 and 0.13, which this one replaces.
    let _ = fs::remove_file(append_path_suffix(exe_path, ".old"));
    let _ = fs::remove_file(exe_path.with_extension("old.exe"));
}

fn cleanup_old_runtimes(cache_root: &Path, current_dir_name: &str) {
    if let Ok(siblings) = fs::read_dir(cache_root) {
        for sib in siblings.flatten() {
            let name = sib.file_name();
            let name_str = name.to_string_lossy();
            if name_str.starts_with("v-") && name_str != current_dir_name {
                let _ = fs::remove_dir_all(sib.path());
            }
        }
    }
}

fn trailer_bounds_valid(payload_offset: u64, payload_len: u64, file_len: u64) -> bool {
    payload_offset
        .checked_add(payload_len)
        .and_then(|end| end.checked_add(TRAILER_LEN))
        == Some(file_len)
}

fn run() -> Result<(), String> {
    wait_for_previous_process();

    let exe_path = env::current_exe().map_err(|e| format!("current_exe: {e}"))?;
    cleanup_updater_artifacts(&exe_path);
    persist_stable_launcher_path(&exe_path);

    let mut f = File::open(&exe_path).map_err(|e| format!("open exe: {e}"))?;
    let file_len = f
        .metadata()
        .map_err(|e| format!("metadata: {e}"))?
        .len();
    if file_len < TRAILER_LEN {
        return Err("O cyder.exe não contém os dados embutidos do aplicativo.".to_string());
    }

    f.seek(SeekFrom::End(-(TRAILER_LEN as i64)))
        .map_err(|e| format!("seek trailer: {e}"))?;
    let mut trailer = [0u8; 56];
    f.read_exact(&mut trailer)
        .map_err(|e| format!("read trailer: {e}"))?;
    drop(f);

    if &trailer[48..56] != TRAILER_MAGIC {
        return Err("Falta a assinatura do pacote embutido no cyder.exe.".to_string());
    }

    let payload_offset = u64::from_le_bytes(trailer[0..8].try_into().unwrap());
    let payload_len = u64::from_le_bytes(trailer[8..16].try_into().unwrap());
    let sha256: [u8; 32] = trailer[16..48].try_into().unwrap();
    if !trailer_bounds_valid(payload_offset, payload_len, file_len) {
        return Err(
            "O arquivo cyder.exe foi baixado pela metade ou está corrompido. Baixe-o novamente."
                .to_string(),
        );
    }

    let build_id = hex_lower(&sha256[..8]);
    let full_hex = hex_lower(&sha256);
    let cache_root = runtime_cache_root();
    let target_name = format!("v-{build_id}");
    let target_dir = cache_root.join(&target_name);

    if cache_root.is_dir() || fs::create_dir_all(&cache_root).is_ok() {
        let _ = env::set_current_dir(&cache_root);
    }

    if !is_ready(&target_dir, &full_hex) {
        fs::create_dir_all(&cache_root)
            .map_err(|e| format!("Não foi possível criar a pasta de cache {}: {e}", cache_root.display()))?;
        let _ = env::set_current_dir(&cache_root);
        let lock = ExtractLock::acquire();
        if !lock.locked {
            if !is_ready(&target_dir, &full_hex) {
                return Err(
                    "Outra instância do Waveform está extraindo uma atualização. Aguarde alguns segundos e abra novamente."
                        .to_string(),
                );
            }
        } else if !is_ready(&target_dir, &full_hex) {
            extract_runtime(
                &exe_path,
                payload_offset,
                payload_len,
                &sha256,
                &full_hex,
                &build_id,
                &cache_root,
                &target_dir,
            )?;
        }
    }

    cleanup_old_runtimes(&cache_root, &target_name);

    let app_exe = target_dir.join("cyder.exe");
    Command::new(&app_exe)
        .current_dir(&target_dir)
        .env("POLY_LAUNCHER_EXE", &exe_path)
        .env_remove("POLY_WAIT_PID")
        .args(env::args_os().skip(1))
        .spawn()
        .map_err(|e| format!("Não foi possível iniciar o Waveform ({}): {e}", app_exe.display()))?;

    Ok(())
}

fn main() {
    if let Err(err) = run() {
        show_error(&err);
        process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ephemeral_launcher_paths_are_rejected() {
        assert!(is_ephemeral_launcher_path(Path::new("")));
        assert!(is_ephemeral_launcher_path(Path::new(
            r"C:\Users\Test\AppData\Local\Cyder\runtime\v-1234abcd\cyder.exe"
        )));
        assert!(is_ephemeral_launcher_path(Path::new(
            r"C:\Users\Test\AppData\Roaming\com.polyhrom\cyder\ota_update\Cyder-update-2185.exe"
        )));
        assert!(is_ephemeral_launcher_path(Path::new(
            r"C:\Users\Test\AppData\Local\Temp\cyder.exe"
        )));
    }

    #[test]
    fn stable_launcher_paths_are_accepted() {
        assert!(!is_ephemeral_launcher_path(Path::new(
            r"C:\Users\Test\Desktop\cyder.exe"
        )));
        assert!(!is_ephemeral_launcher_path(Path::new(
            r"C:\Users\Test\Downloads\Cyder-1.5.56+183.exe"
        )));
        assert!(!is_ephemeral_launcher_path(Path::new(
            r"C:\Users\Test\AppData\Local\Cyder\cyder.exe"
        )));
    }

    #[test]
    fn trailer_bounds_rejects_u64_overflow() {
        assert!(trailer_bounds_valid(100, 200, 300 + TRAILER_LEN));
        assert!(!trailer_bounds_valid(100, 200, 300 + TRAILER_LEN + 1));
        assert!(!trailer_bounds_valid(u64::MAX, 1, TRAILER_LEN));
        assert!(!trailer_bounds_valid(u64::MAX - TRAILER_LEN + 1, 0, 0));
        assert!(!trailer_bounds_valid(u64::MAX - 10, 0, 45));
    }
}
