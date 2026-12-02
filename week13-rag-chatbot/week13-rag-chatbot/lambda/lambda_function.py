"""캠퍼스 길잡이 RAG API (AWS Lambda, Python)

POST /chat   {"question": "...", "category": "all|academic|graduation|campus|scholarship"}
GET  /health
흐름: Bedrock Knowledge Base Retrieve(상위 5개) → Claude(Converse)로 근거 기반 답변 → 출처 반환
"""
import json
import os
import re

import boto3

KB_ID = os.environ["KB_ID"]
MODEL_ID = os.environ.get("MODEL_ID", "global.anthropic.claude-haiku-4-5-20251001-v1:0")
TOP_K = int(os.environ.get("TOP_K", "5"))
MIN_SCORE = float(os.environ.get("MIN_SCORE", "0.2"))
CATEGORIES = {"academic": "학사", "graduation": "졸업", "campus": "캠퍼스생활", "scholarship": "장학"}
NO_ANSWER = (
    "확인 가능한 자료가 없습니다. 정확한 내용은 담당 부서에 문의해 주세요.\n"
    "· 학사·졸업: 소속 학과 사무실 또는 학사지원과\n"
    "· 장학: 학생지원과 장학팀\n"
    "· 캠퍼스 생활: 학생과"
)

agent_rt = boto3.client("bedrock-agent-runtime")
bedrock_rt = boto3.client("bedrock-runtime")

SYSTEM_PROMPT = """너는 대학 공식 문서만 근거로 답하는 '캠퍼스 길잡이' 챗봇이다.
규칙:
1. 반드시 아래 <documents> 안의 내용만 근거로 한국어로 답한다. 추측하거나 외부 지식을 쓰지 않는다.
2. 근거로 사용한 문장 끝에 해당 문서 번호를 [1], [2] 형식으로 표시한다.
3. 문서에 질문에 대한 답이 없으면 다른 말 없이 정확히 NO_ANSWER 라고만 출력한다.
4. 3~6문장 이내로 간결하게, 필요하면 목록을 사용한다."""


def _resp(status, body):
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json; charset=utf-8"},
        "body": json.dumps(body, ensure_ascii=False),
    }


def retrieve(question, category):
    cfg = {"vectorSearchConfiguration": {"numberOfResults": TOP_K}}
    if category in CATEGORIES:
        cfg["vectorSearchConfiguration"]["filter"] = {"equals": {"key": "category", "value": category}}
    res = agent_rt.retrieve(
        knowledgeBaseId=KB_ID,
        retrievalQuery={"text": question},
        retrievalConfiguration=cfg,
    )
    docs = []
    for r in res.get("retrievalResults", []):
        if r.get("score", 0) < MIN_SCORE:
            continue
        meta = r.get("metadata", {})
        docs.append({
            "text": r["content"]["text"],
            "title": meta.get("title", "제목 없음"),
            "date": meta.get("date", ""),
            "category": CATEGORIES.get(meta.get("category"), ""),
            "page": int(meta["x-amz-bedrock-kb-document-page-number"]) if meta.get("x-amz-bedrock-kb-document-page-number") else None,
            "score": round(r.get("score", 0), 3),
        })
    return docs


def generate(question, docs):
    context = "\n\n".join(
        f'<document index="{i}" title="{d["title"]}" date="{d["date"]}">\n{d["text"]}\n</document>'
        for i, d in enumerate(docs, 1)
    )
    res = bedrock_rt.converse(
        modelId=MODEL_ID,
        system=[{"text": SYSTEM_PROMPT}],
        messages=[{"role": "user", "content": [{"text": f"<documents>\n{context}\n</documents>\n\n질문: {question}"}]}],
        inferenceConfig={"maxTokens": 700, "temperature": 0},
    )
    text = res["output"]["message"]["content"][0]["text"].strip()
    return text, res.get("usage", {})


def lambda_handler(event, context):
    route = event.get("routeKey", "")
    if route.startswith("GET"):
        return _resp(200, {"status": "ok", "kb": KB_ID, "model": MODEL_ID})

    try:
        body = json.loads(event.get("body") or "{}")
    except json.JSONDecodeError:
        return _resp(400, {"error": "JSON 형식이 올바르지 않습니다."})
    question = (body.get("question") or "").strip()
    category = body.get("category", "all")
    if not question:
        return _resp(400, {"error": "질문을 입력해 주세요."})
    if len(question) > 500:
        return _resp(400, {"error": "질문은 500자 이내로 입력해 주세요."})

    try:
        docs = retrieve(question, category)
    except Exception as e:  # KB 검색 실패 → 원인 로그 + 사용자용 메시지
        print(json.dumps({"q": question, "error": "retrieve", "detail": repr(e)}, ensure_ascii=False))
        return _resp(502, {"error": "문서 검색 중 오류가 발생했습니다. 잠시 후 다시 시도해 주세요."})
    if not docs:
        print(json.dumps({"q": question, "cat": category, "result": "no_docs"}, ensure_ascii=False))
        return _resp(200, {"answer": NO_ANSWER, "sources": [], "answered": False})

    try:
        answer, usage = generate(question, docs)
    except Exception as e:  # 모델 호출 실패(권한·쿼터·모델 접근) → 원인 로그 + 사용자용 메시지
        print(json.dumps({"q": question, "error": "generate", "detail": repr(e)}, ensure_ascii=False))
        return _resp(502, {"error": "답변 생성 중 오류가 발생했습니다. 잠시 후 다시 시도해 주세요."})
    if "NO_ANSWER" in answer:
        print(json.dumps({"q": question, "cat": category, "result": "no_answer", "usage": usage}, ensure_ascii=False))
        return _resp(200, {"answer": NO_ANSWER, "sources": [], "answered": False})

    # 답변에서 실제 인용된 번호만 출처로 반환 (같은 문서는 한 번만)
    cited = sorted({int(n) for n in re.findall(r"\[(\d+)\]", answer) if 0 < int(n) <= len(docs)})
    sources, seen = [], {}
    for n in cited or range(1, len(docs) + 1):
        d = docs[n - 1]
        if d["title"] in seen:  # 같은 문서의 다른 조각이면 번호·페이지만 추가
            s = sources[seen[d["title"]]]
            s["ns"].append(n)
            if d["page"] and d["page"] not in s["pages"]:
                s["pages"].append(d["page"])
            continue
        seen[d["title"]] = len(sources)
        sources.append({"ns": [n], "title": d["title"], "date": d["date"], "category": d["category"],
                        "pages": [d["page"]] if d["page"] else [], "excerpt": d["text"][:200]})
    print(json.dumps({"q": question, "cat": category, "result": "answered", "cited": cited, "usage": usage}, ensure_ascii=False))
    return _resp(200, {"answer": answer, "sources": sources, "answered": True})
