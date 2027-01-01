graph import {
    edge FeedForCli: core.feed --> cli {
        join,
        load_feed,
        publish,
        remove_post,
        toggle_like
    }
    edge FeedForUi: core.feed --> core.ui {
        Feed,
        join,
        load_feed,
        publish,
        remove_post,
        toggle_like
    }
    edge ScoringForFeed: core.scoring --> core.feed { Score, reputation }
    edge ScoringForUi: core.scoring --> core.ui { Score }
    edge ThemeForUi: core.theme --> core.ui { C, S }
    edge UiForShells: core.ui --> desktop | mobile | web { FeedApp }

    core.feed ++> cli { join, load_feed, publish, remove_post, toggle_like }
    core.ui ++> desktop | mobile | web { FeedApp }
}

graph import core {
    feed ++> ui { Feed, join, load_feed, publish, remove_post, toggle_like }
    scoring ++> [
        feed { Score, reputation },
        ui { Score },
    ]
    theme ++> ui { C, S }
}
