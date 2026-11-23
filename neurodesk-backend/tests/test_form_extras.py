"""Form automation extras: editing earlier pages of a multi-page form, custom drop-downs and split dates, saved details,
templates and the CV search. Same simulated browser as test_form_automation.py."""

import json

import pytest

from app.database.models import FormField
from test_browser_chat import Chat, connect
from test_form_automation import URL, chat, fld, filled, op, schema, session_of, setup  # noqa: F401  (fixtures and helpers)

P1 = [fld("full_name", "Full name", required=True), fld("email", "Email", "email", True)]
P2 = [fld("role", "Role applied for", required=True)]


def page1(vals):
    return schema(filled(vals, P1), has_submit=False, has_next=True)


def page2(vals):
    return schema(filled(vals, P2), has_submit=True, has_next=False)


def two_page_review(chat):
    connect(chat)
    chat.say(f"fill the form {URL}\nFull name: Zain\nemail z@example.com\nRole applied for: Developer")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(page1({}))
    chat.pc({"results": {k: {"ok": True, "value": v} for k, v in chat.plan()["args"]["values"].items()}})
    chat.pc(page1({"full_name": "Zain", "email": "z@example.com"}))
    chat.say("confirm page")
    chat.pc({"clicked": "next", "url": URL})
    chat.pc(page2({}))
    chat.pc({"results": {"role": {"ok": True, "value": "Developer"}}})
    chat.pc(page2({"role": "Developer"}))
    return session_of(chat)


# ---------------------------------------------------------------- earlier pages


def test_an_earlier_page_can_be_edited_and_the_form_comes_forward_again(chat):
    s = two_page_review(chat)
    assert s.workflow_status == "READY_FOR_REVIEW"
    v = int(s.draft_version)
    chat.say("set full name to Zain U")
    assert (
        op(chat) == "form_nav"
        and chat.plan()["args"] == {"which": "back"}
        and any("Going back to page 1" in m["content"] for m in chat.messages())
    )
    chat.pc({"clicked": "back", "url": URL})
    assert op(chat) == "form_schema" and chat.plan()["purpose"]["mode"] == "page_read"
    chat.pc(page1({"full_name": "Zain", "email": "z@example.com"}))
    assert op(chat) == "form_fill" and chat.plan()["args"]["values"] == {
        "full_name": "Zain U"
    }  # only the changed value is written
    chat.pc({"results": {"full_name": {"ok": True, "value": "Zain U"}}})
    assert op(chat) == "form_schema" and chat.plan()["purpose"]["mode"] == "readback"
    chat.pc(page1({"full_name": "Zain U", "email": "z@example.com"}))
    assert op(chat) == "form_nav" and chat.plan()["args"] == {"which": "next"}
    chat.pc({"clicked": "next", "url": URL})
    assert op(chat) == "form_schema" and chat.plan()["purpose"]["mode"] == "page_read"
    chat.pc(page2({"role": "Developer"}))
    s = session_of(chat)
    assert s.workflow_status == "READY_FOR_REVIEW" and s.draft_version == v + 1 and "Zain U" in chat.last()["content"]
    assert not [t for t in chat.tasks() if json.loads(t.execution_plan)["args"].get("which") == "submit"]
    assert "walk" not in (s.page_json or "")


def test_editing_an_earlier_page_voids_an_approval(chat, client, auth, db):
    s = two_page_review(chat)
    sid, v = s.id, s.draft_version
    base = f"/form-automation/sessions/{sid}"
    assert client.post(f"{base}/approve", json={"draft_version": v}, headers=auth).status_code == 200
    assert client.patch(f"{base}/fields/email", json={"value": "new@example.com"}, headers=auth).status_code == 200
    db.expire_all()
    assert (
        session_of(chat).approved_draft_hash is None
        and op(chat) == "form_nav"
        and chat.plan()["args"] == {"which": "back"}
    )
    assert client.post(f"{base}/submit", headers=auth).status_code == 409


def test_failing_to_go_back_does_not_leave_a_wrong_form(chat):
    two_page_review(chat)
    chat.say("set email to other@example.com")
    chat.pc({"code": "no_button", "error": "The back button is not on the page."}, ok=False)
    s = session_of(chat)
    assert s.workflow_status == "VALIDATION_FAILED" and "may still show the old value" in chat.last()["content"]
    assert "walk" not in (s.page_json or "")


# ---------------------------------------------------------------- custom widgets


def test_custom_dropdown_is_chosen_by_its_own_step(chat):
    fields = [fld("city", "Which city?", "listbox", True, options=["Lahore", "Karachi"], control="aria_list")]
    connect(chat)
    chat.say(f"fill the form {URL}\nWhich city?: Karachi")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(schema(fields))
    assert op(chat) == "form_pick" and chat.plan()["args"] == {"key": "city", "value": "Karachi"}
    chat.pc({"value": "Karachi"})
    assert op(chat) == "form_schema" and chat.plan()["purpose"]["mode"] == "readback"
    chat.pc(schema(filled({"city": "Karachi"}, fields)))
    s = session_of(chat)
    assert s.workflow_status == "READY_FOR_REVIEW" and "Karachi" in chat.last()["content"]
    assert all(json.loads(t.execution_plan)["op"] != "form_fill" for t in chat.tasks())


def test_custom_dropdown_that_cannot_be_chosen_is_reported(chat):
    fields = [fld("city", "Which city?", "listbox", True, options=["Lahore", "Karachi"], control="aria_list")]
    connect(chat)
    chat.say(f"fill the form {URL}\nWhich city?: Karachi")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(schema(fields))
    chat.pc({"code": "no_option", "error": "No such choice. Choices: Lahore"}, ok=False)
    assert any("could not choose" in m["content"] for m in chat.messages())


def test_split_date_is_one_date_field(chat):
    fields = [fld("arrival", "Arrival date", "date", True, control="split_date")]
    connect(chat)
    chat.say(f"fill the form {URL}\nArrival date: 2026-11-05")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(schema(fields))
    assert op(chat) == "form_fill" and chat.plan()["args"]["values"] == {"arrival": "2026-11-05"}
    chat.pc({"results": {"arrival": {"ok": True, "value": "2026-11-05"}}})
    chat.pc(schema(filled({"arrival": "2026-11-05"}, fields)))
    assert session_of(chat).workflow_status == "READY_FOR_REVIEW"


# ---------------------------------------------------------------- saved details and templates


def say(chat, text):
    chat.say(text)
    return chat.last()["content"]


def test_saved_details_are_used_only_with_consent_and_show_their_source(chat, client, auth, db):
    assert "Saved **Phone number**" in say(chat, "save for forms: Phone number: +92 300 1234567")
    assert "sensitive" in say(chat, "save for forms: Passport number: AB1234567")
    items = client.get("/form-automation/profile", headers=auth).json()
    pp = next(i for i in items if i["label"] == "Passport number")
    assert pp["sensitive"] and pp["value"] == "(sensitive, hidden)" and not pp["allow_auto_use"]
    assert next(i for i in items if i["label"] == "Phone number")["value"] == "+92 300 1234567"
    fields = [
        fld("full_name", "Full name", required=True),
        fld("phone", "Phone number", "tel"),
        fld("passport", "Passport number"),
    ]
    connect(chat)
    chat.say(f"fill the form {URL}")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(schema(fields))
    s = session_of(chat)
    f = {x.stable_key: x for x in db.query(FormField).filter(FormField.session_id == s.id)}
    assert (
        json.loads(f["phone"].proposed_value_json) == "+92 300 1234567" and f["phone"].value_source == "saved_profile"
    )
    assert (
        f["passport"].proposed_value_json is None and f["full_name"].value_source == "account_profile"
    )  # sensitive: offered; the name comes from the account
    texts = " ".join(m["content"] for m in chat.messages())
    assert "From your saved details: Phone number" in texts and "need your OK before use: Passport number" in texts
    chat.say("use saved passport number")
    db.expire_all()
    p = db.query(FormField).filter(FormField.session_id == s.id, FormField.stable_key == "passport").one()
    assert (
        json.loads(p.proposed_value_json) == "AB1234567"
        and "Using your saved **Passport number**" in chat.last()["content"]
    )
    assert "Deleted" in say(chat, "forget saved phone number")
    assert [i["label"] for i in client.get("/form-automation/profile", headers=auth).json()] == ["Passport number"]
    assert "no saved detail" in say(chat, "forget saved favourite colour")


def test_saving_details_after_a_form_skips_sensitive_ones(chat, client, auth):
    fields = [fld("full_name", "Full name", required=True), fld("cnic", "CNIC number")]
    connect(chat)
    chat.say(f"fill the form {URL}\nFull name: Zain\nCNIC number: 12345-1234567-1")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(schema(fields))
    chat.say("save my details")
    assert "Saved for future forms: Full name" in chat.last()["content"] and "asked each time" in chat.last()["content"]
    items = {i["label"]: i for i in client.get("/form-automation/profile", headers=auth).json()}
    assert (
        items["Full name"]["source"].startswith("form:")
        and items["CNIC number"]["sensitive"]
        and not items["CNIC number"]["allow_auto_use"]
    )


def test_saved_details_api_validates_and_deletes(client, auth):
    r = client.put("/form-automation/profile", json={"label": "City", "value": "Lahore"}, headers=auth).json()
    assert r["value"] == "Lahore" and not r["sensitive"]
    assert (
        client.put(
            "/form-automation/profile",
            json={"label": "Bank account", "value": "123", "allow_auto_use": True},
            headers=auth,
        ).json()["allow_auto_use"]
        is False
    )
    assert client.put("/form-automation/profile", json={"label": " ", "value": "x"}, headers=auth).status_code == 400
    assert client.delete(f"/form-automation/profile/{r['id']}", headers=auth).status_code == 200
    assert client.delete(f"/form-automation/profile/{r['id']}", headers=auth).status_code == 404


def test_a_template_remembers_mappings_never_answers(chat, client, auth, db):
    say(chat, "save for forms: Full name: Zain Ul Abidin")
    cv = fld("cv", "CV (PDF)", "file", True, value=[], accept=".pdf")
    connect(chat)
    chat.say(f"fill the form {URL}")
    chat.pc({"url": URL, "title": "Job", "tab_id": 5})
    chat.pc(schema([fld("full_name", "Full name", required=True), cv]))
    chat.say("save this form as a template Job form")
    t = client.get("/form-automation/templates", headers=auth).json()[0]
    assert t["name"] == "Job form" and t["domain"] == "forms.example.com"
    assert {"label": "Full name", "vault_key": "full name"} in t["mappings"] and {
        "label": "CV (PDF)",
        "doc_type": "cv",
    } in t["mappings"]
    assert "Zain" not in json.dumps(t)  # mappings only, never the answers
    chat.say("cancel the form")
    chat.say(f"fill the form {URL}")
    chat.pc({"url": URL, "title": "Job", "tab_id": 5})
    chat.pc(schema([fld("applicant", "Applicant name", required=True), cv]))
    assert "Using your template **Job form**" in " ".join(
        m["content"] for m in chat.messages()
    ) or "From your saved details" in " ".join(m["content"] for m in chat.messages())
    assert "list" in say(chat, "show my form templates") or "Job form" in chat.last()["content"]
    assert client.delete(f"/form-automation/templates/{t['id']}", headers=auth).status_code == 200


# ---------------------------------------------------------------- finding a document


def test_find_my_cv_lists_candidates_and_asks_before_attaching(chat):
    connect(chat)
    chat.say(f"fill the form {URL}")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(schema([fld("cv", "CV (PDF)", "file", True, value=[], accept=".pdf")]))
    assert "find my cv" in chat.last()["content"].lower()
    chat.say("find my CV")
    assert op(chat) == "file_find" and chat.plan()["args"] == {"doc_type": "cv"}
    n = len(chat.tasks())
    chat.pc(
        {
            "doc_type": "cv",
            "searched": ["C:\\Users\\me\\Documents"],
            "candidates": [
                {
                    "name": "Zain_CV_2026.pdf",
                    "path": "C:\\Users\\me\\Documents\\Zain_CV_2026.pdf",
                    "size": 20480,
                    "modified": "2026-10-01",
                },
                {
                    "name": "resume old.pdf",
                    "path": "C:\\Users\\me\\Documents\\jobs\\resume old.pdf",
                    "size": 10240,
                    "modified": "2025-01-01",
                },
            ],
        }
    )
    t = chat.last()["content"]
    assert (
        "never inside the files" in t and "Zain_CV_2026.pdf" in t and "resume old.pdf" in t and len(chat.tasks()) == n
    )  # nothing attached yet
    chat.say("use 2")
    assert op(chat) == "file_check" and chat.plan()["args"] == {
        "path": "C:\\Users\\me\\Documents\\jobs\\resume old.pdf"
    }
    n = len(chat.tasks())
    chat.say("1")  # the question was answered: a bare number is not a second choice
    assert len(chat.tasks()) == n


def test_find_my_cv_with_nothing_found(chat):
    connect(chat)
    chat.say(f"fill the form {URL}")
    chat.pc({"url": URL, "title": "x", "tab_id": 5})
    chat.pc(schema([fld("cv", "CV", "file", True, value=[], accept=".pdf")]))
    chat.say("find my resume")
    chat.pc({"doc_type": "cv", "searched": ["C:\\Users\\me\\Documents"], "candidates": []})
    assert "found no CV" in chat.last()["content"] and "Give the full path" in chat.last()["content"]
