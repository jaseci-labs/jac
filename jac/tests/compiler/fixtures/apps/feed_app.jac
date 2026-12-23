"""File-rooted `feed` service app that leans on a shared pure helper."""

import from .shared_fmt { stamp }

def:pub relay(name: str) -> Item {
    return Item(text=stamp(name));
}

obj Item {
    has text: str;
}

walker Feed {
    has text: str;

    can go with Root entry {
        report Item(text=stamp(self.text));
    }
}
