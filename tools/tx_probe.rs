//! Send exactly one 802.11 frame on a mac80211 monitor interface through an
//! AF_PACKET raw socket: mgmt (Probe Request, default), ctl (RTS) or data.
//!
//! Build:  rustc -O tx_probe.rs
//! Usage:  ./tx_probe <ifname> <addr1> [mgmt|ctl|data]
//!         ./tx_probe --dump <ifname> <addr1> [mgmt|ctl|data]    (send nothing)
//! ctl and data accept a unicast addr1 only.
//! TX_PROBE_SRC=<mac> replaces addr2, which is the interface address by default.

use std::env;
use std::fs;
use std::io;
use std::mem::size_of;
use std::process;

const AF_PACKET: i32 = 17;
const SOCK_RAW: i32 = 3;
const ETH_P_ALL: u16 = 0x0003;
const ARPHRD_IEEE80211_RADIOTAP: u32 = 803;

/// Type 0 (management), subtype 4 (Probe Request).
const FC_PROBE_REQ: u16 = 0x0040;
/// Type 1 (control), subtype 11 (RTS).
const FC_RTS: u16 = 0x00b4;
/// Type 2 (data), subtype 0 (Data), ToDS and FromDS clear.
const FC_DATA: u16 = 0x0008;
/// LLC/SNAP with EtherType 0x88b5 (IEEE 802 local experimental), 8 byte payload.
const DATA_BODY: [u8; 16] = [
    0xaa, 0xaa, 0x03, 0x00, 0x00, 0x00, 0x88, 0xb5, b't', b'x', b'_', b'p', b'r', b'o', b'b', b'e',
];
const BROADCAST: [u8; 6] = [0xff; 6];

/// struct sockaddr_ll from <linux/if_packet.h>
#[repr(C)]
struct SockaddrLl {
    sll_family: u16,
    sll_protocol: u16,
    sll_ifindex: i32,
    sll_hatype: u16,
    sll_pkttype: u8,
    sll_halen: u8,
    sll_addr: [u8; 8],
}

/// Minimal Radiotap header: no optional fields. Little endian.
#[repr(C, packed)]
struct RadiotapHeader {
    version: u8,
    pad: u8,
    len: u16,
    present: u32,
}

#[repr(C, packed)]
struct MgmtHeader {
    frame_control: u16,
    duration: u16,
    addr1: [u8; 6],
    addr2: [u8; 6],
    addr3: [u8; 6],
    seq_ctrl: u16,
}

#[repr(C, packed)]
struct ProbeRequest {
    radiotap: RadiotapHeader,
    hdr: MgmtHeader,
    /// SSID element, zero length: wildcard
    ssid: [u8; 2],
    /// Supported Rates element: 1, 2, 5.5, 11 (basic), 6, 9, 12, 18 Mb/s
    rates: [u8; 10],
    /// Extended Supported Rates element: 24, 36, 48, 54 Mb/s
    ext_rates: [u8; 6],
}

extern "C" {
    fn socket(domain: i32, ty: i32, protocol: i32) -> i32;
    fn bind(fd: i32, addr: *const SockaddrLl, addrlen: u32) -> i32;
    fn sendto(
        fd: i32,
        buf: *const u8,
        len: usize,
        flags: i32,
        addr: *const SockaddrLl,
        addrlen: u32,
    ) -> isize;
    fn close(fd: i32) -> i32;
}

fn die(msg: String) -> ! {
    eprintln!("tx_probe: {}", msg);
    process::exit(1);
}

fn parse_mac(text: &str) -> Option<[u8; 6]> {
    let mut mac = [0u8; 6];
    let mut count = 0;

    for part in text.split(':') {
        if count == 6 || part.len() != 2 || !part.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        mac[count] = u8::from_str_radix(part, 16).ok()?;
        count += 1;
    }

    if count == 6 {
        Some(mac)
    } else {
        None
    }
}

fn format_mac(mac: &[u8; 6]) -> String {
    mac.iter()
        .map(|b| format!("{:02x}", b))
        .collect::<Vec<_>>()
        .join(":")
}

fn sysfs(ifname: &str, attr: &str) -> String {
    let path = format!("/sys/class/net/{}/{}", ifname, attr);

    match fs::read_to_string(&path) {
        Ok(value) => value.trim().to_string(),
        Err(e) => die(format!("{}: {}", path, e)),
    }
}

fn sysfs_u32(ifname: &str, attr: &str) -> u32 {
    match sysfs(ifname, attr).parse() {
        Ok(value) => value,
        Err(e) => die(format!("bad sysfs value for {}: {}", attr, e)),
    }
}

fn build_frame(src: [u8; 6], dst: [u8; 6]) -> ProbeRequest {
    ProbeRequest {
        radiotap: RadiotapHeader {
            version: 0,
            pad: 0,
            len: (size_of::<RadiotapHeader>() as u16).to_le(),
            present: 0,
        },
        hdr: MgmtHeader {
            frame_control: FC_PROBE_REQ.to_le(),
            duration: 0,
            addr1: dst,
            addr2: src,
            // broadcast: wildcard BSSID; unicast: the receiver is the BSSID
            addr3: dst,
            seq_ctrl: 0,
        },
        ssid: [0, 0],
        rates: [1, 8, 0x82, 0x84, 0x8b, 0x96, 0x0c, 0x12, 0x18, 0x24],
        ext_rates: [50, 4, 0x30, 0x48, 0x60, 0x6c],
    }
}

fn frame_bytes(frame: &ProbeRequest) -> &[u8] {
    // repr(C, packed) with integer and byte array fields only: no padding
    unsafe {
        std::slice::from_raw_parts(
            frame as *const ProbeRequest as *const u8,
            size_of::<ProbeRequest>(),
        )
    }
}

/// Radiotap header followed by an RTS or a Data frame.
fn build_other(kind: &str, src: [u8; 6], dst: [u8; 6]) -> Vec<u8> {
    // Radiotap: version 0, pad, len 8, empty present bitmap
    let mut buf = vec![0, 0, 8, 0, 0, 0, 0, 0];
    let fc = if kind == "ctl" { FC_RTS } else { FC_DATA };

    buf.extend_from_slice(&fc.to_le_bytes());
    buf.extend_from_slice(&[0, 0]);
    buf.extend_from_slice(&dst);
    buf.extend_from_slice(&src);
    if kind == "data" {
        buf.extend_from_slice(&dst);
        buf.extend_from_slice(&[0, 0]);
        buf.extend_from_slice(&DATA_BODY);
    }
    buf
}

fn send_one(ifindex: i32, buf: &[u8]) -> io::Result<usize> {
    let addr = SockaddrLl {
        sll_family: AF_PACKET as u16,
        sll_protocol: ETH_P_ALL.to_be(),
        sll_ifindex: ifindex,
        sll_hatype: 0,
        sll_pkttype: 0,
        sll_halen: 0,
        sll_addr: [0; 8],
    };
    let addrlen = size_of::<SockaddrLl>() as u32;

    unsafe {
        let fd = socket(AF_PACKET, SOCK_RAW, i32::from(ETH_P_ALL.to_be()));
        if fd < 0 {
            return Err(io::Error::last_os_error());
        }

        if bind(fd, &addr, addrlen) < 0 {
            let err = io::Error::last_os_error();
            close(fd);
            return Err(err);
        }

        let sent = sendto(fd, buf.as_ptr(), buf.len(), 0, &addr, addrlen);
        let result = if sent < 0 {
            Err(io::Error::last_os_error())
        } else {
            Ok(sent as usize)
        };
        close(fd);
        result
    }
}

fn main() {
    let mut args: Vec<String> = env::args().skip(1).collect();
    let dump = args.first().map_or(false, |a| a == "--dump");
    if dump {
        args.remove(0);
    }
    if args.len() < 2 || args.len() > 3 {
        die("usage: tx_probe [--dump] <ifname> <addr1> [mgmt|ctl|data]".to_string());
    }
    let kind = args.get(2).map_or("mgmt", |s| s.as_str());
    if kind != "mgmt" && kind != "ctl" && kind != "data" {
        die(format!("bad frame type: {}", kind));
    }

    let ifname = &args[0];
    if ifname.is_empty() || ifname.contains('/') || ifname.contains("..") {
        die("bad interface name".to_string());
    }

    let dst = match parse_mac(&args[1]) {
        Some(mac) => mac,
        None => die(format!("bad MAC address: {}", args[1])),
    };
    // addr1 is either the broadcast address or one individual address
    if dst != BROADCAST && (dst[0] & 0x01 != 0 || dst == [0; 6]) {
        die("addr1 must be broadcast or a unicast address".to_string());
    }

    if kind != "mgmt" && dst == BROADCAST {
        die(format!("{} needs a unicast addr1", kind));
    }

    let src_text = env::var("TX_PROBE_SRC").unwrap_or_else(|_| sysfs(ifname, "address"));
    let src = match parse_mac(&src_text) {
        Some(mac) => mac,
        None => die("cannot parse the interface address".to_string()),
    };

    let buf = if kind == "mgmt" {
        frame_bytes(&build_frame(src, dst)).to_vec()
    } else {
        build_other(kind, src, dst)
    };

    println!(
        "{}: addr1={} addr2={} len={} (radiotap {} + 802.11 {})",
        kind,
        format_mac(&dst),
        format_mac(&src),
        buf.len(),
        size_of::<RadiotapHeader>(),
        buf.len() - size_of::<RadiotapHeader>()
    );

    if dump {
        for line in buf.chunks(16) {
            let hex: Vec<String> = line.iter().map(|b| format!("{:02x}", b)).collect();
            println!("  {}", hex.join(" "));
        }
        return;
    }

    if sysfs_u32(ifname, "type") != ARPHRD_IEEE80211_RADIOTAP {
        die(format!("{} is not a monitor interface", ifname));
    }
    let ifindex = sysfs_u32(ifname, "ifindex") as i32;

    match send_one(ifindex, &buf) {
        Ok(n) if n == buf.len() => println!("sent 1 frame, {} bytes, on {}", n, ifname),
        Ok(n) => die(format!("short send: {} of {} bytes", n, buf.len())),
        Err(e) => die(format!("AF_PACKET send on {}: {}", ifname, e)),
    }
}
