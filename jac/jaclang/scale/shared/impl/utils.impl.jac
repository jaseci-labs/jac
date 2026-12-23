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
