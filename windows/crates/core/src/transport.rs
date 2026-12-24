//! HTTP/1.1 over an AF_UNIX socket, one connection per request.

use std::collections::HashMap;
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};
use std::time::Duration;

use serde::Deserialize;
use socket2::{Domain, SockAddr, Socket, Type};

/// Longest socket path in bytes: `sun_path` holds 108 with its terminator.
pub const MAX_SOCKET_PATH: usize = 107;
/// Largest response, and largest decoded body, that is accepted.
pub const MAX_RESPONSE: usize = 64 * 1024 * 1024;
/// Default limit for each socket read or write.
pub const TIMEOUT: Duration = Duration::from_secs(90);

/// Failure of a backend request. The `Display` text is safe to show and holds no secrets.
#[derive(Clone, Debug, PartialEq, Eq, thiserror::Error)]
pub enum BackendError {
    #[error("The local backend socket path is invalid.")]
    InvalidSocketPath,
    #[error("Could not connect to the local Messenger backend.")]
    ConnectionFailed,
    #[error("The local backend request failed.")]
    RequestFailed,
    /// Broken HTTP framing, or JSON that does not match the expected shape.
    #[error("The local backend returned an invalid response.")]
    InvalidResponse,
    /// A non-2xx answer. Branch on `status`; `message` is meant for people.
    #[error("{}", http_message(*status, code.as_deref(), message, request_id.as_deref()))]
    Http { status: u16, code: Option<String>, message: String, request_id: Option<String> },
    /// An argument was rejected before anything was sent.
    #[error("The request is invalid: {0}.")]
    InvalidRequest(&'static str),
    #[error("Could not prepare the attachment.")]
    StagingFailed,
    #[error("The local Messenger backend did not become ready.")]
    NotReady,
    #[error("The backend returned an incomplete sign-in response.")]
    InvalidLoginResponse,
    #[error(
        "The backend could not confirm that Messenger sent the attachment. Check the conversation before retrying."
    )]
    FileSendUncertain,
}

impl BackendError {
    /// HTTP status, when the backend answered.
    pub fn status(&self) -> Option<u16> {
        match self {
            Self::Http { status, .. } => Some(*status),
            _ => None,
        }
    }

    /// The request may have reached the network, so a repeated send could duplicate a message.
    pub fn is_ambiguous(&self) -> bool {
        matches!(self, Self::RequestFailed | Self::InvalidResponse)
            || matches!(self, Self::Http { status, .. } if *status >= 500)
    }
}

fn http_message(status: u16, code: Option<&str>, message: &str, request_id: Option<&str>) -> String {
    let message = message.trim();
    match (code, request_id) {
        (Some(code), Some(id)) => format!("{code}: {message} (request ID: {id})"),
        (Some(code), None) => format!("{code}: {message}"),
        (None, _) if message.is_empty() => format!("The local backend returned HTTP {status}."),
        (None, _) => message.to_owned(),
    }
}

/// Whether `path` fits in a socket address.
pub fn socket_path_fits(path: &Path) -> bool {
    path.to_str().is_some_and(|p| !p.is_empty() && p.len() <= MAX_SOCKET_PATH && !p.contains('\0'))
}

/// Blocking transport. Prefer [`crate::api::BackendClient`], which runs it off the UI thread.
#[derive(Clone, Debug)]
pub struct UnixHttpTransport {
    pub socket_path: PathBuf,
    timeout: Duration,
}

impl UnixHttpTransport {
    pub fn new(socket_path: impl Into<PathBuf>) -> Self {
        Self { socket_path: socket_path.into(), timeout: TIMEOUT }
    }

    /// Changes the limit for each socket read or write.
    pub fn with_timeout(self, timeout: Duration) -> Self {
        Self { timeout, ..self }
    }

    /// Whether something accepts connections on the socket.
    pub fn can_connect(&self) -> bool {
        self.connect().is_ok()
    }

    fn connect(&self) -> Result<Socket, BackendError> {
        if !socket_path_fits(&self.socket_path) {
            return Err(BackendError::InvalidSocketPath);
        }
        let connect = || -> io::Result<Socket> {
            let socket = Socket::new(Domain::UNIX, Type::STREAM, None)?;
            socket.set_read_timeout(Some(self.timeout))?;
            socket.set_write_timeout(Some(self.timeout))?;
            socket.connect(&SockAddr::unix(&self.socket_path)?)?;
            Ok(socket)
        };
        connect().map_err(|_| BackendError::ConnectionFailed)
    }

    /// Sends one request and returns the decoded body of a 2xx response.
    pub fn request(
        &self,
        method: &str,
        path: &str,
        body: Option<&[u8]>,
        account_id: Option<&str>,
    ) -> Result<Vec<u8>, BackendError> {
        // Anything outside printable ASCII could smuggle a header or a second request.
        let clean = |s: &str| s.bytes().all(|b| (0x21..0x7f).contains(&b));
        if !clean(method) || !path.starts_with('/') || !clean(path) {
            return Err(BackendError::InvalidRequest("malformed path"));
        }
        if !account_id.is_none_or(clean) {
            return Err(BackendError::InvalidRequest("malformed account ID"));
        }

        let mut socket = self.connect()?;
        let mut head = format!(
            "{method} {path} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nX-Request-ID: {}\r\n",
            uuid::Uuid::new_v4()
        );
        if let Some(account) = account_id {
            head += &format!("X-Account-ID: {account}\r\n");
        }
        if let Some(body) = body {
            head += &format!("Content-Type: application/json\r\nContent-Length: {}\r\n", body.len());
        }
        head += "\r\n";
        // The backend may answer and close before reading a whole rejected body, so a failed
        // write still looks for that answer.
        let written = socket.write_all(head.as_bytes()).and_then(|()| socket.write_all(body.unwrap_or_default()));
        match read_response(&mut socket) {
            Ok(raw) if written.is_ok() || !raw.is_empty() => parse_response(&raw),
            Ok(_) => Err(BackendError::RequestFailed),
            Err(error) => Err(error),
        }
    }
}

fn read_response(socket: &mut Socket) -> Result<Vec<u8>, BackendError> {
    let mut response = Vec::new();
    let mut buffer = [0u8; 16 * 1024];
    loop {
        match socket.read(&mut buffer) {
            Ok(0) => return Ok(response),
            Ok(count) => {
                if response.len() + count > MAX_RESPONSE {
                    return Err(BackendError::InvalidResponse);
                }
                response.extend_from_slice(&buffer[..count]);
                // Windows does not always wake a blocked read when the backend closes an AF_UNIX
                // socket, so waiting for the end of the stream could last until the timeout.
                if is_complete(&response) {
                    return Ok(response);
                }
            }
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            // Windows can report the backend's close as a reset. The response still counts when
            // its own framing proves that nothing is missing.
            Err(error)
                if matches!(error.kind(), io::ErrorKind::ConnectionReset | io::ErrorKind::ConnectionAborted)
                    && is_framed(&response) =>
            {
                return Ok(response);
            }
            Err(_) => return Err(BackendError::RequestFailed),
        }
    }
}

type Headers = HashMap<String, String>;

fn split_head(raw: &[u8]) -> Option<(u16, Headers, &[u8])> {
    let end = find(raw, b"\r\n\r\n")?;
    let mut lines = std::str::from_utf8(&raw[..end]).ok()?.split("\r\n");
    let status = lines.next()?.split(' ').filter(|s| !s.is_empty()).nth(1)?.parse().ok()?;
    let mut headers = Headers::new();
    for (name, value) in lines.filter_map(|line| line.split_once(':')) {
        let value = value.trim();
        headers
            .entry(name.trim().to_ascii_lowercase())
            .and_modify(|existing| {
                existing.push_str(", ");
                existing.push_str(value);
            })
            .or_insert_with(|| value.to_owned());
    }
    Some((status, headers, &raw[end + 4..]))
}

fn is_framed(raw: &[u8]) -> bool {
    split_head(raw).is_some_and(|(_, headers, _)| {
        headers.contains_key("content-length") || headers.contains_key("transfer-encoding")
    })
}

/// Whether the response's own framing says that nothing more will follow.
fn is_complete(raw: &[u8]) -> bool {
    let Some((status, headers, body)) = split_head(raw) else { return false };
    if headers.contains_key("transfer-encoding") {
        // The cheap check first: decoding after every read would be quadratic.
        return raw.ends_with(b"\r\n\r\n") && decode_chunked(body).is_some();
    }
    match headers.get("content-length") {
        Some(length) => length.parse().is_ok_and(|length: usize| body.len() >= length),
        None => matches!(status, 204 | 304),
    }
}

/// Splits a raw response, decodes its body and turns non-2xx answers into errors.
pub(crate) fn parse_response(raw: &[u8]) -> Result<Vec<u8>, BackendError> {
    let (status, headers, framed) = split_head(raw).ok_or(BackendError::InvalidResponse)?;
    let body = decode_body(framed, &headers)?;
    if (200..300).contains(&status) { Ok(body) } else { Err(http_error(status, &body)) }
}

fn decode_body(framed: &[u8], headers: &Headers) -> Result<Vec<u8>, BackendError> {
    if let Some(encoding) = headers.get("transfer-encoding") {
        let last = encoding.rsplit(',').next().unwrap_or_default().trim();
        if !last.eq_ignore_ascii_case("chunked") {
            return Err(BackendError::InvalidResponse);
        }
        return decode_chunked(framed).ok_or(BackendError::InvalidResponse);
    }
    if let Some(length) = headers.get("content-length") {
        let length = length.parse::<usize>().ok().filter(|n| *n <= MAX_RESPONSE);
        return length
            .and_then(|n| framed.get(..n))
            .map(<[u8]>::to_vec)
            .ok_or(BackendError::InvalidResponse);
    }
    Ok(framed.to_vec())
}

fn decode_chunked(mut body: &[u8]) -> Option<Vec<u8>> {
    let mut decoded = Vec::new();
    loop {
        let end = find(body, b"\r\n")?;
        let size = std::str::from_utf8(&body[..end]).ok()?.split(';').next()?.trim();
        // `from_str_radix` also accepts a leading sign.
        if !size.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let size = usize::from_str_radix(size, 16).ok()?;
        body = &body[end + 2..];
        if size == 0 {
            // Trailer fields end with an empty line.
            loop {
                match find(body, b"\r\n")? {
                    0 => return Some(decoded),
                    end => body = &body[end + 2..],
                }
            }
        }
        if size > MAX_RESPONSE - decoded.len() {
            return None;
        }
        decoded.extend_from_slice(body.get(..size)?);
        body = body[size..].strip_prefix(b"\r\n")?;
    }
}

fn find(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack.windows(needle.len()).position(|window| window == needle)
}

fn http_error(status: u16, body: &[u8]) -> BackendError {
    #[derive(Deserialize)]
    struct Envelope {
        error: Detail,
    }
    #[derive(Deserialize)]
    struct Detail {
        code: String,
        message: String,
        #[serde(rename = "requestID")]
        request_id: Option<String>,
    }
    match serde_json::from_slice::<Envelope>(body) {
        Ok(Envelope { error }) => {
            BackendError::Http { status, code: Some(error.code), message: error.message, request_id: error.request_id }
        }
        Err(_) => BackendError::Http {
            status,
            code: None,
            message: std::str::from_utf8(body).unwrap_or_default().trim().to_owned(),
            request_id: None,
        },
    }
}

#[cfg(test)]
pub(crate) mod testing {
    //! An in-process backend that answers each connection with a canned response.

    use super::*;
    use std::sync::mpsc;

    pub struct FakeServer {
        pub path: PathBuf,
        /// Raw requests, in order.
        pub requests: mpsc::Receiver<String>,
    }

    /// Serves `responses` one connection at a time.
    pub fn serve(responses: Vec<Vec<u8>>) -> FakeServer {
        let path = std::env::temp_dir().join(format!("mc-{}.sock", &uuid::Uuid::new_v4().simple().to_string()[..12]));
        let listener = Socket::new(Domain::UNIX, Type::STREAM, None).unwrap();
        listener.bind(&SockAddr::unix(&path).unwrap()).unwrap();
        listener.listen(8).unwrap();
        let (sender, requests) = mpsc::channel();
        let socket_path = path.clone();
        std::thread::spawn(move || {
            for response in responses {
                let (mut client, _) = listener.accept().unwrap();
                let _ = sender.send(read_request(&mut client));
                client.write_all(&response).unwrap();
            }
            let _ = std::fs::remove_file(socket_path);
        });
        FakeServer { path, requests }
    }

    fn read_request(client: &mut Socket) -> String {
        let mut raw = Vec::new();
        let mut buffer = [0u8; 4096];
        loop {
            let count = client.read(&mut buffer).unwrap();
            raw.extend_from_slice(&buffer[..count]);
            let Some(end) = find(&raw, b"\r\n\r\n") else { continue };
            let head = String::from_utf8_lossy(&raw[..end]).to_ascii_lowercase();
            let length = head
                .lines()
                .find_map(|line| line.strip_prefix("content-length: "))
                .map_or(0, |n| n.parse::<usize>().unwrap());
            if count == 0 || raw.len() >= end + 4 + length {
                return String::from_utf8_lossy(&raw).into_owned();
            }
        }
    }

    pub fn ok(json: &str) -> Vec<u8> {
        format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{json}", json.len()).into_bytes()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(raw: &str) -> Result<String, BackendError> {
        parse_response(raw.as_bytes()).map(|body| String::from_utf8(body).unwrap())
    }

    #[test]
    fn plain_bodies() {
        assert_eq!(parse("HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nhi there").unwrap(), "hi");
        assert_eq!(parse("HTTP/1.1 204 No Content\r\n\r\n").unwrap(), "");
        assert_eq!(parse("HTTP/1.1 200 OK\r\n\r\nuntil eof").unwrap(), "until eof");
        for bad in [
            "",
            "HTTP/1.1 200 OK\r\n",
            "HTTP/1.1\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nshort",
            "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Length: 67108865\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip\r\n\r\n",
        ] {
            assert_eq!(parse(bad), Err(BackendError::InvalidResponse), "{bad:?}");
        }
    }

    #[test]
    fn chunked_bodies() {
        let chunked = |body: &str| parse(&format!("HTTP/1.1 200 OK\r\nTransfer-Encoding: gzip, Chunked\r\n\r\n{body}"));
        assert_eq!(chunked("5;x=1\r\nhello\r\n6\r\n world\r\n0\r\nTrailer: 1\r\n\r\n").unwrap(), "hello world");
        assert_eq!(chunked("0\r\n\r\n").unwrap(), "");
        for bad in [
            "5\r\nhel",
            "5\r\nhelloXX0\r\n\r\n",
            "z\r\n\r\n",
            "+5\r\nhello\r\n0\r\n\r\n",
            "0\r\n",
            "4000001\r\nx\r\n0\r\n\r\n",
            "ffffffffffffffffff\r\n",
        ] {
            assert_eq!(chunked(bad), Err(BackendError::InvalidResponse), "{bad:?}");
        }
    }

    #[test]
    fn complete_responses_need_no_end_of_stream() {
        for complete in [
            "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nhi",
            "HTTP/1.1 204 No Content\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nhi\r\n0\r\n\r\n",
        ] {
            assert!(is_complete(complete.as_bytes()), "{complete:?}");
            assert!(!is_complete(&complete.as_bytes()[..complete.len() - 1]), "{complete:?}");
        }
        assert!(!is_complete(b"HTTP/1.1 200 OK\r\n\r\nuntil eof"));
        // A chunk that itself ends like a header block.
        assert!(!is_complete(b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n\r\n\r\n"));
    }

    #[test]
    fn error_envelopes() {
        let error = |body: &str| parse(&format!("HTTP/1.1 409 Conflict\r\n\r\n{body}")).unwrap_err();
        let full = error(r#"{"error":{"code":"conflict","message":"busy","requestID":"r1"}}"#);
        assert_eq!(full.status(), Some(409));
        assert_eq!(full.to_string(), "conflict: busy (request ID: r1)");
        assert_eq!(error(r#"{"error":{"code":"conflict","message":"busy"}}"#).to_string(), "conflict: busy");
        assert_eq!(error(" plain text \n").to_string(), "plain text");
        assert_eq!(error("").to_string(), "The local backend returned HTTP 409.");
    }

    #[test]
    fn request_round_trip() {
        let server = testing::serve(vec![
            b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n0\r\n\r\n".to_vec(),
            b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 2\r\n\r\nno".to_vec(),
        ]);
        let transport = UnixHttpTransport::new(&server.path);
        assert_eq!(transport.request("POST", "/v1/x?a=1", Some(b"{\"a\":1}"), Some("42")).unwrap(), b"{}");
        let sent = server.requests.recv().unwrap();
        assert!(sent.starts_with("POST /v1/x?a=1 HTTP/1.1\r\n"), "{sent}");
        for part in ["X-Account-ID: 42\r\n", "Content-Length: 7\r\n", "X-Request-ID: ", "Connection: close\r\n"] {
            assert!(sent.contains(part), "{part}");
        }
        assert!(sent.ends_with("\r\n\r\n{\"a\":1}"));
        assert_eq!(transport.request("GET", "/v1/x", None, None).unwrap_err().status(), Some(401));
        assert!(!server.requests.recv().unwrap().contains("Content-Length"));
    }

    #[test]
    fn rejects_bad_input_before_sending() {
        let transport = UnixHttpTransport::new(std::env::temp_dir().join("missing.sock"));
        assert_eq!(transport.request("GET", "/v1", None, None), Err(BackendError::ConnectionFailed));
        for (path, account) in [("/a b", None), ("/a\r\nX: 1", None), ("a", None), ("/a", Some("1\r\nX: 1"))] {
            assert!(matches!(transport.request("GET", path, None, account), Err(BackendError::InvalidRequest(_))));
        }
        let long = UnixHttpTransport::new("C:/".to_owned() + &"x".repeat(105));
        assert_eq!(long.request("GET", "/v1", None, None), Err(BackendError::InvalidSocketPath));
    }
}
