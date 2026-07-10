from crewai import Agent, Task, Crew, Process

def create_crew_agents():
    researcher = Agent(
        role='Researcher',
        goal='Research desktop state',
        backstory='Expert in system analysis',
        verbose=True,
        allow_delegation=False
    )
    return researcher
