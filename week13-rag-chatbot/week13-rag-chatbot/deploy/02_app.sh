#!/bin/bash
# 2단계: Lambda 코드·권한, API 경로(POST /chat), 웹 화면 배포
set -euo pipefail
cd "$(dirname "$0")/.."
source ~/kb.env
REGION=ap-northeast-2
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
FN=campus-guide-api
MODEL_ID=global.anthropic.claude-haiku-4-5-20251001-v1:0
WEB_BUCKET=campus-guide-web-9544120256
DIST_ID=E30IMNMBLEYNZ3
ROLE=$(aws lambda get-function-configuration --function-name $FN --query Role --output text | awk -F/ '{print $NF}')

echo "[1] Lambda 최소 권한 (Retrieve + Claude 호출)"
MID=${MODEL_ID#global.}
cat > /tmp/lambda-rag.json <<EOF
{"Version":"2012-10-17","Statement":[
{"Effect":"Allow","Action":"bedrock:Retrieve","Resource":"arn:aws:bedrock:$REGION:$ACCOUNT:knowledge-base/$KB_ID"},
{"Effect":"Allow","Action":"bedrock:InvokeModel","Resource":[
 "arn:aws:bedrock:$REGION:$ACCOUNT:inference-profile/$MODEL_ID",
 "arn:aws:bedrock:*::foundation-model/$MID",
 "arn:aws:bedrock:::foundation-model/$MID"]}]}
EOF
aws iam put-role-policy --role-name $ROLE --policy-name rag-bedrock-access --policy-document file:///tmp/lambda-rag.json

echo "[2] Lambda 코드·설정"
(cd lambda && rm -f ../fn.zip && zip -q ../fn.zip lambda_function.py)
aws lambda update-function-code --function-name $FN --zip-file fileb://fn.zip --query LastUpdateStatus --output text
aws lambda wait function-updated --function-name $FN
aws lambda update-function-configuration --function-name $FN --timeout 29 --memory-size 256 \
  --environment "Variables={KB_ID=$KB_ID,MODEL_ID=$MODEL_ID,TOP_K=5,MIN_SCORE=0.2}" --query LastUpdateStatus --output text
aws lambda wait function-updated --function-name $FN
aws logs put-retention-policy --log-group-name /aws/lambda/$FN --retention-in-days 7 2>/dev/null || true

echo "[3] API Gateway: POST /chat"
API_ID=$(aws apigatewayv2 get-apis --query "Items[?Name=='campus-guide-http-api'].ApiId" --output text)
API_URL=$(aws apigatewayv2 get-api --api-id $API_ID --query ApiEndpoint --output text)
INT_ID=$(aws apigatewayv2 get-integrations --api-id $API_ID --query "Items[?contains(IntegrationUri,'$FN')].IntegrationId | [0]" --output text)
if ! aws apigatewayv2 get-routes --api-id $API_ID --query 'Items[].RouteKey' --output text | grep -q 'POST /chat'; then
  aws apigatewayv2 create-route --api-id $API_ID --route-key 'POST /chat' --target integrations/$INT_ID --query RouteKey --output text
fi
aws lambda add-permission --function-name $FN --statement-id apigw-chat --action lambda:InvokeFunction \
  --principal apigateway.amazonaws.com --source-arn "arn:aws:execute-api:$REGION:$ACCOUNT:$API_ID/*/*/chat" >/dev/null 2>&1 || echo " (권한 이미 있음)"
echo " API=$API_URL"

echo "[4] 웹 화면 배포"
sed "s#__API_URL__#$API_URL#" frontend/index.html > /tmp/index.html
aws s3 cp /tmp/index.html s3://$WEB_BUCKET/index.html --content-type 'text/html; charset=utf-8' --cache-control 'no-cache' >/dev/null
aws cloudfront create-invalidation --distribution-id $DIST_ID --paths '/*' --query Invalidation.Status --output text

echo "[5] 동작 테스트"
curl -s $API_URL/health; echo
curl -s -X POST $API_URL/chat -H 'Content-Type: application/json' -d '{"question":"졸업 영어능력 인정 기준이 뭐예요?","category":"all"}'; echo
echo "API_URL=$API_URL" >> ~/kb.env
