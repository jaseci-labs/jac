"""Calls to the same `by llm` functions from sites with different `sem`s in scope."""

import from jaclang.byllm.lib { MockLLM }

glob mock = MockLLM(outputs=[]);

obj Patient {
    has name: str,
        age: int;
}

sem Patient = "Someone visiting the clinic";
sem Patient.age = "Age in whole years";

def triage(who: Patient, note: str) -> str by mock();

sem triage = "Triage the visitor";
sem triage.note = "Free-form intake note";

def triage_at_er(p: Patient) -> str {
    sem triage = "Triage an emergency arrival";
    sem triage.note = "Paramedic handover note";
    return triage(p, "chest pain");
}

def triage_at_desk(p: Patient) -> str {
    return triage(p, "checkup");
}

async def atriage(who: Patient, note: str) -> str by mock();

def atriage_at_er(p: Patient) -> any {
    sem atriage.note = "Async paramedic note";
    return atriage(p, "fall");
}

def admit(name: str) -> Patient by mock();

def admit_child(name: str) -> Patient {
    sem Patient = "A child visiting the paediatric ward";
    return admit(name);
}

def lookup_chart(chart_id: str) -> str {
    return f"chart {chart_id}";
}

sem lookup_chart = "Fetch a patient's chart";
sem lookup_chart.chart_id = "Hospital chart number";

def review(who: Patient) -> str by mock(tools=[lookup_chart]);

def review_at_records(p: Patient) -> str {
    sem lookup_chart.chart_id = "Records-office filing code";
    return review(p);
}

def triage_flagged(p: Patient, flag: bool) -> str {
    if flag {
        sem triage = "Triage a flagged arrival";
    }
    sem Patient.name = "Legal full name, as on the chart";
    return triage(p, "flagged");
}

obj Desk {
    def greet(who: Patient) -> str by mock();
}

def greet_at_er(d: Desk, p: Patient) -> str {
    sem Desk.greet.who = "Arrival brought in by ambulance";
    return d.greet(p);
}
