from app.services.ai_service import generate_execution_plan


def create_agent():
    return {
        "status": "ready",
        "description": "LangChain agent scaffold available",
        "example_plan": generate_execution_plan("Open VS Code")
    }
