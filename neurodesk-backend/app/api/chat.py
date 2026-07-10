from fastapi import APIRouter, HTTPException
from pydantic import BaseModel
import os
from openai import OpenAI
from app.core.config import settings

router = APIRouter(prefix="/chat", tags=["Chat"])

class ChatRequest(BaseModel):
    input: str
    model: str = "llama-3.1-8b-instant"

@router.post("/groq")
def chat_with_groq(request: ChatRequest):
    api_key = settings.GROQ_API_KEY or os.environ.get("GROQ_API_KEY")
    if not api_key:
        raise HTTPException(status_code=500, detail="GROQ_API_KEY is not configured in .env")

    client = OpenAI(
        api_key=api_key,
        base_url="https://api.groq.com/openai/v1",
    )

    try:
        # Trying the user-provided code structure
        response = client.responses.create(
            input=request.input,
            model=request.model,
        )
        return {"output_text": response.output_text}
    except AttributeError:
        # Fallback to standard OpenAI completions format if responses.create doesn't exist
        try:
            response = client.chat.completions.create(
                messages=[{"role": "user", "content": request.input}],
                model=request.model,
            )
            return {"output_text": response.choices[0].message.content}
        except Exception as e:
            raise HTTPException(status_code=500, detail=str(e))
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))

class AutomationRequest(BaseModel):
    prompt: str

@router.post("/generate-automation")
def generate_automation(request: AutomationRequest):
    api_key = settings.GROQ_API_KEY or os.environ.get("GROQ_API_KEY")
    if not api_key:
        raise HTTPException(status_code=500, detail="GROQ_API_KEY is not configured in .env")

    client = OpenAI(
        api_key=api_key,
        base_url="https://api.groq.com/openai/v1",
    )

    system_prompt = """You are a highly capable Windows OS and File System Automation Agent.
Your job is to convert the user's natural language request into a valid, safe Windows PowerShell script.
Use `winget` for software installation requests.
You MUST output ONLY a valid JSON object, with no markdown formatting, no code blocks, and no extra text.
The JSON object must have this exact structure:
{
  "type": "powershell",
  "command": "<the full powershell script to execute>"
}
"""

    try:
        response = client.chat.completions.create(
            messages=[
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": request.prompt}
            ],
            model="llama-3.1-8b-instant", # default fast model on groq
            response_format={"type": "json_object"}
        )
        # return the raw JSON string that Groq outputted
        import json
        return json.loads(response.choices[0].message.content)
    except Exception as e:
        raise HTTPException(status_code=500, detail=str(e))
