import from urllib.parse { urlparse }

glob _LOOPBACK_HOSTS: set[str] = {'127.0.0.1', 'localhost', '::1'};

def is_safe_loopback_redirect(url: str | None) -> bool;

def _fail(code: str, message: str, status: int) -> TransportResponse;
