import logging;

glob _logger = logging.getLogger(__name__),
     HOP_BY_HOP: set[str] = {
         "connection",
         "keep-alive",
         "proxy-authenticate",
         "proxy-authorization",
         "proxy-connection",
         "te",
         "trailer",
         "transfer-encoding",
         "upgrade"
     },
     _HOP_BY_HOP: set[str] = HOP_BY_HOP | {"host", "content-length"};


def _filtered_headers(resp: any) -> dict[str, str];

async def raw_forward(
    method: str, url: str, headers: dict[str, str], body: bytes, timeout: int = 30
) -> tuple[int, dict[str, str], bytes] | None;


obj ForwardResult {
    has status: int,
        headers: dict[str, str],
        _resp: any;

    def to_response -> StreamingResponse;
    async def cleanup -> None;
}


async def stream_forward(
    method: str, url: str, headers: dict[str, str], body: bytes, timeout: int = 30
) -> ForwardResult | None;
