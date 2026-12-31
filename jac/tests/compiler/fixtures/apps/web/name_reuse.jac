import from ..social_app { greet }
import from ..feed_app { relay as echo }

def:pub Clash -> JsxElement {
    async can with entry {
        import from ..social_app { relay as greet }
        await greet("x");
    }

    async def first {
        import from ..social_app { greet as echo }
        await echo("y");
    }

    async def second {
        import from ..social_app { relay as echo }
        await echo("z");
    }

    <div/>
}
