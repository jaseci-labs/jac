impl is_safe_loopback_redirect(url: str | None) -> bool {
    if not url {
        return False;
    }
    try {
        parsed = urlparse(url);
    } except Exception {
        return False;
    }
    if parsed.scheme not in ('http', 'https') {
        return False;
    }

    host = parsed.hostname;
    return host in _LOOPBACK_HOSTS;
}

impl _fail(code: str, message: str, status: int) -> TransportResponse {
    return TransportResponse.fail(
        code=code, message=message, meta=Meta(extra={'http_status': status})
    );
}
