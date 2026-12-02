# 캠퍼스 길잡이 — 대학 공식 문서 기반 RAG 챗봇 (MVP)

학사 공지·장학금·졸업 요건 등 대학 공식 문서를 근거로, 학생 질문에 **출처와 함께** 답하는 웹 챗봇입니다.
(클라우드아키텍처 13주차 과제 — 충남대학교 컴퓨터융합학부 이한나)

- 서비스 접속 주소: https://d34bbm36e3jr4y.cloudfront.net
- API: `https://vo0lecuppk.execute-api.ap-northeast-2.amazonaws.com` (`POST /chat`, `GET /health`)
- 리전: 아시아 태평양(서울) `ap-northeast-2`

## 아키텍처

```
[브라우저] ──HTTPS──> CloudFront ──OAC──> S3 (campus-guide-web, index.html)
     │
     └── POST /chat ──> API Gateway (HTTP API) ──> Lambda (campus-guide-api, Python)
                                                     │ 1) Retrieve (상위 5개, 카테고리 필터)
                                                     ▼
                                     Bedrock Knowledge Base (campus-guide-kb)
                                       ├─ 데이터 소스: S3 (campus-guide-docs) PDF + metadata.json
                                       ├─ 임베딩: Titan Text Embeddings V2 (1024차원)
                                       └─ 벡터 저장소: Amazon S3 Vectors (campus-guide-index)
                                                     │ 2) Converse (근거 문서 안에서만 답변)
                                                     ▼
                                     Claude Haiku 4.5 (global 교차 리전 추론 프로필)
로그: CloudWatch Logs (7일 보존) — 질문, 결과(answered/no_answer), 토큰 사용량, 오류
```

| 구성 요소 | 서비스 | 선택 이유 |
|---|---|---|
| 웹 | CloudFront + S3 | 서버 없이 정적 호스팅, HTTPS |
| API | API Gateway HTTP API + Lambda | 사용량 과금, REST API보다 저렴 |
| 검색 | Bedrock Knowledge Bases + S3 Vectors | 상시 비용 없는 벡터 저장소 (OpenSearch Serverless 대비 큰 절감) |
| 생성 | Claude Haiku 4.5 | 저비용, 한국어 품질, 근거 기반 지시 준수 |

## 동작 방식

1. 사용자가 질문과 카테고리(전체/학사/졸업/장학/캠퍼스생활)를 보냄
2. Lambda가 Knowledge Base `Retrieve`로 관련 문서 조각 상위 5개를 검색 (`category` 메타데이터 필터, 유사도 0.2 미만 제외)
3. 검색 결과가 없으면 **"확인 가능한 자료가 없습니다" + 담당 부서 안내** 반환
4. 있으면 문서를 `<documents>`로 감싸 Claude에 전달 → 문서 안에서만, 문장마다 `[번호]`를 붙여 답하도록 지시. 근거가 없으면 모델이 `NO_ANSWER` 출력 → 답변 불가 안내
5. 답변에서 실제로 인용된 번호만 골라 **문서명·게시일·페이지·근거 문장**을 출처로 반환

## 폴더 구조

```
lambda/lambda_function.py   RAG API (Retrieve → Converse, 답변 불가 처리, 출처 정리, 오류 처리)
frontend/index.html         질문 입력·카테고리 선택·답변·출처 표시 웹 화면 (단일 파일)
deploy/01_kb.sh             S3 Vectors 인덱스, KB IAM 역할, Knowledge Base, 데이터 소스, Sync 생성
deploy/02_app.sh            Lambda 코드·최소 권한, API 경로(POST /chat), 웹 배포
data/                       문서 메타데이터(.metadata.json)와 실습용 가상 장학 FAQ
docs/                       실행 화면 캡처, 디버깅 이력
```

## 데이터

| 카테고리 | 문서 |
|---|---|
| 학사 `academic` | 교육과정 해설 2026, 교양과목 목록, 교양 이수방법, 마이크로디그리, 학사업무 안내 |
| 졸업 `graduation` | 2026 졸업이수학점, 졸업 영어능력 인정 기준 |
| 캠퍼스생활 `campus` | 복지시설, 편의시설, 셔틀버스, 학생증 발급 |
| 장학 `scholarship` | 장학금 FAQ (**실습용 가상 문서**) |

- 원본 PDF는 학교 홈페이지 공개 자료이며 저장소에는 메타데이터만 포함합니다.
- 메타데이터의 게시일은 실습용 **임의 값**입니다.
- 청킹: 고정 크기 300토큰, 20% 겹침

## 배포 방법 (AWS CloudShell)

```bash
# 문서 업로드 후
aws s3 sync data/ s3://campus-guide-docs-9544120256/   # PDF는 같은 폴더에 함께 둠
bash deploy/01_kb.sh      # Knowledge Base 생성 + Sync
bash deploy/02_app.sh     # Lambda/API/웹 배포 + 동작 테스트
```

사전 조건: Bedrock 콘솔에서 Anthropic 모델 사용 사례(use case) 양식 제출

## 비용 절감 설계

- 벡터 저장소로 OpenSearch Serverless 대신 **S3 Vectors** 사용 → 상시 요금 없음
- 생성 모델은 가장 저렴한 **Haiku**, 응답 최대 700토큰, 검색 5개로 입력 토큰 제한
- 크롤러 없이 수동 업로드(MVP), CloudWatch 로그 7일 보존
- 실측: 질문 1건 약 입력 1,800 / 출력 340 토큰
