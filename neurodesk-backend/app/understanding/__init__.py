"""Command understanding: sits between the user's message and the existing planner (see pipeline.py).

normalizer -> intent -> context_resolver -> retrieval (capabilities, examples, memory, live state) -> feasibility ->
structured intent. It never executes anything and never approves anything: the Permission Engine and the Task
Orchestrator stay the authorities, and everything that reaches them is built from the Tool Registry.
"""
