# 디버깅 이력

| # | 단계 | 오류 현상 | 원인 | 수정 내용 | 수정 후 확인 결과 |
|---|---|---|---|---|---|
| 1 | 문서 업로드 | CloudShell에서 zip을 풀어 S3에 동기화했는데 메타데이터 13개만 올라가고 PDF 11개가 빠짐 (`pdf ok 11` 출력에도 불구) | 홈 디렉터리에 이전 주차 실습 zip(week4~week11)이 남아 있어 `glob('~/*.zip')[0]`이 문서 zip이 아닌 다른 zip을 열었음. 매칭 0건이었는데 출력문은 매핑 개수를 찍어 성공처럼 보였음 | 용량이 가장 큰 zip을 고르도록 `max(..., key=os.path.getsize)`로 변경, 실제로 쓴 파일 수를 출력 | `pdf written 11`, 버킷 총 24개 객체·11,055,168바이트로 로컬과 일치 |
| 2 | 웹 테스트 | 첫 질문은 정상 답변, 이후 화면에 **Internal Server Error** | CloudWatch Logs: `ResourceNotFoundException: Model use case details have not been submitted for this account` — Anthropic 모델은 계정당 1회 사용 사례 양식 제출 필요 | Bedrock 모델 카탈로그 → *Submit use case details* 양식 제출 | 15분 후 오류 메시지가 #4로 바뀜(양식은 반영됨) |
| 3 | 오류 처리 | #2 상황에서 Lambda가 예외를 그대로 던져 API Gateway가 일반 500("Internal Server Error")만 반환 → 사용자·로그 모두 원인 파악 어려움 | `retrieve()`/`generate()` 호출에 예외 처리가 없었음 | 두 호출을 `try/except`로 감싸 502 + 한국어 안내 메시지 반환, 질문·단계·예외 내용을 JSON 로그로 기록 | 화면에 "답변 생성 중 오류가 발생했습니다…" 표시, 로그에 `"error": "generate"`와 원인이 남음 → #4 원인을 바로 찾는 데 사용 |
| 4 | 모델 접근 | 양식 제출 후에도 답변 생성 실패. 로그: `AccessDeniedException: ... not authorized to perform the required AWS Marketplace actions (aws-marketplace:ViewSubscriptions, aws-marketplace:Subscribe)` | 서버리스 모델은 **최초 호출 시 계정의 Marketplace 구독이 자동 생성**되는데, 최초 호출 주체였던 Lambda 실행 역할에는 Marketplace 권한이 없음. 실패 직후에는 CloudShell 재호출도 같은 오류가 캐시되어 반환 | Lambda에 Marketplace 권한을 주는 대신(최소 권한 유지) 관리자 콘솔의 **Bedrock Playground에서 Claude Haiku 4.5를 1회 호출**해 계정 단위 구독을 활성화 | Playground 응답 정상 → 웹 대표 질문 6개 모두 정상 답변 |
| 5 | 검색 품질 | "컴퓨터융합학부 졸업 이수학점은?" 질문에 "확인 가능한 자료가 없습니다" | 오류가 아니라 **문서 확인 결과**: 2026학년도 졸업이수학점 표에는 학과명이 `컴퓨터인공지능학부`로 개편되어 있어 해당 이름이 문서에 없음. 근거 없는 답을 지어내지 않고 답변 불가로 처리한 것은 의도한 동작 | 예시 질문을 문서상 학과명(`컴퓨터인공지능학부`)으로 수정. 향후 과제: 학과 별칭(구 명칭) 사전 추가 | "컴퓨터인공지능학부 심화단수전공 졸업 이수학점" → **130학점**, 출처 2건(졸업이수학점 p.12, 교육과정 해설 p.245) |

## 사전 예방한 문제

| 항목 | 예상 문제 | 적용한 조치 |
|---|---|---|
| S3 Vectors 메타데이터 제한 | KB 청크 원문이 필터 가능 메타데이터(2KB 제한)에 들어가면 Sync 실패 | 인덱스 생성 시 `AMAZON_BEDROCK_TEXT`, `AMAZON_BEDROCK_METADATA`를 non-filterable로 지정 → Sync 12/12 성공 |
| 한글 파일명 | Windows 압축 해제 시 메타데이터 파일명이 깨져 PDF와 연결 끊김 | S3 키를 영문 파일명으로 통일, 한글 제목은 메타데이터 `title`에 저장 |
| Lambda 타임아웃 | 기본 3초로는 검색+생성 불가 | 29초(HTTP API 한도 30초 미만), 메모리 256MB |
| 모델 호출 방식 | Haiku 4.5는 온디맨드 모델 ID 직접 호출 불가 | `global.` 교차 리전 추론 프로필 ID 사용, IAM에 프로필·파운데이션 모델 ARN 모두 허용 |
| 답변 마크다운 | 모델이 `**굵게**`를 출력해 화면에 별표가 그대로 보임 | 프론트엔드에서 굵게 표시로 변환 |
| 비용 | 기본 벡터 스토어(OpenSearch Serverless)는 상시 과금 | S3 Vectors 선택, Budgets 월 $5 알림(기존 `monthly-5usd`, 20%/100%/예측 100%) 확인 |
