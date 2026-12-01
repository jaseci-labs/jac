"""Python library whose annotations use string forward references.

Mirrors real libraries: httpx declares `TypeVar("U", bound="AsyncClient")` for
`__aenter__`, and aiohttp annotates `__aiter__` as `"AsyncStreamIterator[_T]"`.
"""

import typing

T = typing.TypeVar("T", bound="Client")
V = typing.TypeVar("V")


class Client:
    def __enter__(self: T) -> T:
        return self

    def __exit__(self, *args: object) -> None:
        pass

    def me(self: T) -> T:
        return self

    def ping(self) -> int:
        return 1


class Box(typing.Generic[V]):
    def __init__(self, item: V) -> None:
        self.item = item

    def get(self) -> V:
        return self.item


def box_str() -> "Box[int]":
    return Box(2)


class ChunkIter(typing.Generic[V]):
    def __iter__(self) -> "ChunkIter[V]":
        return self

    def __next__(self) -> V:
        raise StopIteration


def chunks() -> ChunkIter[bytes]:
    return ChunkIter()


class Builder:
    def me(self: "B") -> "B":
        return self


B = typing.TypeVar("B", bound="Builder")


def maybe_box() -> "Box[int] | None":
    return None


def maybe_int() -> "typing.Optional[int]":
    return None


def described() -> "the result":  # not a type: stays a str literal
    return "x"


S = typing.TypeVar("S", "Client", "Builder")


def pick(item: S) -> S:
    return item


M = typing.TypeVar("M", bound="Missing")


def keep(item: M) -> M:
    return item
