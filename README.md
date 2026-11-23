# 캠퍼스 길잡이 (Campus Guide) — RAG 챗봇

대학 공식 문서(학사 공지·장학금·졸업 요건)를 근거로 출처와 함께 답하는 웹 챗봇

## 아키텍처 (ap-northeast-2)
| 구성 요소 | 서비스 | 리소스 |
|---|---|---|
| 웹 프론트엔드 | CloudFront + S3 | campus-guide-web-9544120256 |
| 백엔드 API | API Gateway(HTTP API) + Lambda | campus-guide-http-api / campus-guide-api |
| 문서 저장소 | Amazon S3 | campus-guide-docs-9544120256 |
| 벡터 저장소 | Amazon S3 Vectors | campus-guide-vectors-9544120256 / campus-guide-index |
| 임베딩 모델 | Titan Text Embeddings V2 (1024차원) | - |
| 생성 모델 | Claude (Amazon Bedrock) | - |

## 디렉터리
- `frontend/` : S3 + CloudFront로 배포되는 정적 웹
- `backend/lambda/campus-guide-api/` : API Gateway에 연결된 Lambda 함수 (Python, arm64)

## 테스트 엔드포인트
- 웹: https://d34bbm36e3jr4y.cloudfront.net
- API: GET https://vo0lecuppk.execute-api.ap-northeast-2.amazonaws.com/health

## Lambda 배포
```bash
cd backend/lambda/campus-guide-api
zip -q function.zip lambda_function.py
aws lambda update-function-code --function-name campus-guide-api --zip-file fileb://function.zip
```
