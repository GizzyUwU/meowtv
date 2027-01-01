//! rkey - Ed25519 challenge-response helper for the key-auth telnet login.
//!
//! Used by appstore/store/remote/login.sh (the login program handed to
//! RootMyRoku's busybox telnetd setup).  Static ARMv7 binary, no runtime deps.
//!
//!   rkey nonce                          print a 32-byte hex nonce (/dev/urandom)
//!   rkey verify <nonce> <sig> [keys]    exit 0 when sig is a valid Ed25519
//!                                       signature over b"rshd-auth-v1:"+nonce
//!                                       by any ssh-ed25519 key in <keys>
//!                                       (default /nvram/appstore/remote/authorized_keys)
//!
//! The authorized_keys file is the usual OpenSSH format, one key per line:
//!   ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... comment

use std::env;
use std::fs;
use std::io::Read;
use std::process::ExitCode;

use base64::Engine as _;
use ed25519_dalek::{Signature, Verifier, VerifyingKey};

const DOMAIN: &[u8] = b"rshd-auth-v1:";
const DEFAULT_KEYS: &str = "/nvram/appstore/remote/authorized_keys";

fn hex_encode(b: &[u8]) -> String {
    let mut s = String::with_capacity(b.len() * 2);
    for x in b {
        s.push_str(&format!("{:02x}", x));
    }
    s
}

fn hex_decode(s: &str) -> Option<Vec<u8>> {
    let s = s.trim();
    if s.len() % 2 != 0 {
        return None;
    }
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len() / 2);
    for i in (0..b.len()).step_by(2) {
        let hi = (b[i] as char).to_digit(16)?;
        let lo = (b[i + 1] as char).to_digit(16)?;
        out.push(((hi << 4) | lo) as u8);
    }
    Some(out)
}

fn nonce() -> Option<[u8; 32]> {
    let mut f = fs::File::open("/dev/urandom").ok()?;
    let mut n = [0u8; 32];
    f.read_exact(&mut n).ok()?;
    Some(n)
}

/// Parse OpenSSH ssh-ed25519 lines into verifying keys.
fn load_keys(path: &str) -> Vec<VerifyingKey> {
    let text = fs::read_to_string(path).unwrap_or_default();
    let mut keys = Vec::new();
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut it = line.split_whitespace();
        if it.next().unwrap_or("") != "ssh-ed25519" {
            continue;
        }
        let b64 = match it.next() {
            Some(v) => v,
            None => continue,
        };
        let blob = match base64::engine::general_purpose::STANDARD.decode(b64) {
            Ok(b) => b,
            Err(_) => continue,
        };
        // string "ssh-ed25519", string key[32]
        if blob.len() < 8 {
            continue;
        }
        let l1 = u32::from_be_bytes([blob[0], blob[1], blob[2], blob[3]]) as usize;
        if l1 != 11 || blob.len() < 4 + l1 + 4 {
            continue;
        }
        if &blob[4..4 + l1] != b"ssh-ed25519" {
            continue;
        }
        let o = 4 + l1;
        let l2 = u32::from_be_bytes([blob[o], blob[o + 1], blob[o + 2], blob[o + 3]]) as usize;
        if l2 != 32 || blob.len() < o + 4 + 32 {
            continue;
        }
        let mut kb = [0u8; 32];
        kb.copy_from_slice(&blob[o + 4..o + 4 + 32]);
        if let Ok(vk) = VerifyingKey::from_bytes(&kb) {
            keys.push(vk);
        }
    }
    keys
}

fn verify(nonce_hex: &str, sig_hex: &str, keys_path: &str) -> bool {
    let nonce = match hex_decode(nonce_hex) {
        Some(n) if n.len() == 32 => n,
        _ => return false,
    };
    let sigb = match hex_decode(sig_hex) {
        Some(s) if s.len() == 64 => s,
        _ => return false,
    };
    let sig = match Signature::from_slice(&sigb) {
        Ok(s) => s,
        Err(_) => return false,
    };
    let mut msg = Vec::with_capacity(DOMAIN.len() + nonce.len());
    msg.extend_from_slice(DOMAIN);
    msg.extend_from_slice(&nonce);
    for k in load_keys(keys_path) {
        if k.verify(&msg, &sig).is_ok() {
            return true;
        }
    }
    false
}

fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    match args.get(1).map(|s| s.as_str()) {
        Some("nonce") => match nonce() {
            Some(n) => {
                println!("{}", hex_encode(&n));
                ExitCode::SUCCESS
            }
            None => ExitCode::FAILURE,
        },
        Some("verify") => {
            let n = args.get(2).map(|s| s.as_str()).unwrap_or("");
            let s = args.get(3).map(|s| s.as_str()).unwrap_or("");
            let keys = args
                .get(4)
                .map(|s| s.as_str())
                .unwrap_or(DEFAULT_KEYS);
            if verify(n, s, keys) {
                ExitCode::SUCCESS
            } else {
                ExitCode::FAILURE
            }
        }
        _ => {
            eprintln!("usage: rkey nonce | rkey verify <nonce-hex> <sig-hex> [authorized_keys]");
            ExitCode::from(2)
        }
    }
}
