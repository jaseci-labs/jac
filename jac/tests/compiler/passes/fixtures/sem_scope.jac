"""Use-site scoped `sem`: each call to the same `by llm` function sees the `sem`s
lexically in scope where it is called."""

import from jaclang.byllm.lib { MockLLM }

glob llm = MockLLM(outputs=[]);

obj Person {
    has name: str,
        age: int;
}

sem Person = "A human being";
sem Person.age = "Age in whole years";

obj Pet {
    has nick: str;

    sem nick = "Nickname the owner uses";
}

enum Mood { HAPPY, SAD }

sem Mood = "Emotional state";

def describe(who: Person, mood: Mood, pet: Pet) -> str by llm();

sem describe = "Describe someone";
sem describe.who = "The person being described";

def clinic(p: Person, m: Mood, pt: Pet) -> str {
    sem describe.who = "The patient being examined";
    sem Person.name = "Legal full name";
    return describe(p, m, pt);
}

def plain(p: Person, m: Mood, pt: Pet) -> str {
    return describe(p, m, pt);
}

def nested(p: Person, m: Mood, pt: Pet, flag: bool) -> str {
    sem Person.age = "Outer age";
    if flag {
        sem Person.age = "Inner age";
        return describe(p, m, pt);
    }
    return describe(p, m, pt);
}

glob lambda_describe = lambda (p: Person, m: Mood, pt: Pet) -> str {
    sem describe = "Describe someone, from a lambda";
    return describe(p, m, pt);
};

obj Clerk {
    def note(who: Person) -> str by llm();
}

sem Clerk.note.who = "The visitor at the counter";

def at_desk(c: Clerk, p: Person) -> str {
    sem Clerk.note.who = "The visitor being registered";
    return c.note(p);
}

obj Reader {
    def run(text: str) -> str by llm();
}

obj Counter {
    def run(n: int) -> str by llm();
}

def narrowed(x: Reader | Counter) -> str {
    sem Reader.run.text = "Text to read aloud";
    if isinstance(x, Reader) {
        return x.run("text");
    }
    return x.run(3);
}
