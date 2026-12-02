#!/bin/bash
# 1단계: S3 Vectors 기반 Bedrock Knowledge Base 생성
set -euo pipefail
REGION=ap-northeast-2
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
DOC_BUCKET=campus-guide-docs-9544120256
VEC_BUCKET=campus-guide-vectors-9544120256
INDEX=campus-guide-index
ROLE=campus-guide-kb-role
EMBED_ARN=arn:aws:bedrock:$REGION::foundation-model/amazon.titan-embed-text-v2:0

echo "[1] 벡터 버킷/인덱스"
aws s3vectors create-vector-bucket --vector-bucket-name $VEC_BUCKET 2>/dev/null || echo " (이미 있음)"
aws s3vectors create-index --vector-bucket-name $VEC_BUCKET --index-name $INDEX \
  --data-type float32 --dimension 1024 --distance-metric cosine \
  --metadata-configuration '{"nonFilterableMetadataKeys":["AMAZON_BEDROCK_TEXT","AMAZON_BEDROCK_METADATA"]}' 2>/dev/null || echo " (이미 있음)"
INDEX_ARN=$(aws s3vectors get-index --vector-bucket-name $VEC_BUCKET --index-name $INDEX --query index.indexArn --output text)
echo " $INDEX_ARN"

echo "[2] KB IAM 역할"
cat > /tmp/kb-trust.json <<EOF
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"bedrock.amazonaws.com"},"Action":"sts:AssumeRole",
"Condition":{"StringEquals":{"aws:SourceAccount":"$ACCOUNT"}}}]}
EOF
cat > /tmp/kb-policy.json <<EOF
{"Version":"2012-10-17","Statement":[
{"Effect":"Allow","Action":"bedrock:InvokeModel","Resource":"$EMBED_ARN"},
{"Effect":"Allow","Action":"s3:ListBucket","Resource":"arn:aws:s3:::$DOC_BUCKET"},
{"Effect":"Allow","Action":"s3:GetObject","Resource":"arn:aws:s3:::$DOC_BUCKET/*"},
{"Effect":"Allow","Action":["s3vectors:PutVectors","s3vectors:GetVectors","s3vectors:DeleteVectors","s3vectors:QueryVectors","s3vectors:GetIndex"],"Resource":"$INDEX_ARN"}]}
EOF
aws iam create-role --role-name $ROLE --assume-role-policy-document file:///tmp/kb-trust.json >/dev/null 2>&1 || echo " (역할 이미 있음)"
aws iam put-role-policy --role-name $ROLE --policy-name kb-access --policy-document file:///tmp/kb-policy.json
ROLE_ARN=arn:aws:iam::$ACCOUNT:role/$ROLE
sleep 15

echo "[3] Knowledge Base"
KB_ID=$(aws bedrock-agent list-knowledge-bases --query "knowledgeBaseSummaries[?name=='campus-guide-kb'].knowledgeBaseId" --output text)
if [ -z "$KB_ID" ]; then
KB_ID=$(aws bedrock-agent create-knowledge-base --name campus-guide-kb --role-arn $ROLE_ARN \
  --knowledge-base-configuration "{\"type\":\"VECTOR\",\"vectorKnowledgeBaseConfiguration\":{\"embeddingModelArn\":\"$EMBED_ARN\",\"embeddingModelConfiguration\":{\"bedrockEmbeddingModelConfiguration\":{\"dimensions\":1024,\"embeddingDataType\":\"FLOAT32\"}}}}" \
  --storage-configuration "{\"type\":\"S3_VECTORS\",\"s3VectorsConfiguration\":{\"indexArn\":\"$INDEX_ARN\"}}" \
  --query knowledgeBase.knowledgeBaseId --output text)
fi
echo " KB_ID=$KB_ID"
for i in $(seq 1 20); do S=$(aws bedrock-agent get-knowledge-base --knowledge-base-id $KB_ID --query knowledgeBase.status --output text); [ "$S" = ACTIVE ] && break; sleep 3; done
echo " status=$S"

echo "[4] 데이터 소스 (고정 300토큰, 20% 겹침)"
DS_ID=$(aws bedrock-agent list-data-sources --knowledge-base-id $KB_ID --query 'dataSourceSummaries[0].dataSourceId' --output text)
if [ "$DS_ID" = "None" ] || [ -z "$DS_ID" ]; then
DS_ID=$(aws bedrock-agent create-data-source --knowledge-base-id $KB_ID --name campus-guide-docs \
  --data-source-configuration "{\"type\":\"S3\",\"s3Configuration\":{\"bucketArn\":\"arn:aws:s3:::$DOC_BUCKET\"}}" \
  --vector-ingestion-configuration '{"chunkingConfiguration":{"chunkingStrategy":"FIXED_SIZE","fixedSizeChunkingConfiguration":{"maxTokens":300,"overlapPercentage":20}}}' \
  --query dataSource.dataSourceId --output text)
fi
echo " DS_ID=$DS_ID"

echo "[5] Sync(인제스트)"
JOB=$(aws bedrock-agent start-ingestion-job --knowledge-base-id $KB_ID --data-source-id $DS_ID --query ingestionJob.ingestionJobId --output text)
for i in $(seq 1 120); do
  S=$(aws bedrock-agent get-ingestion-job --knowledge-base-id $KB_ID --data-source-id $DS_ID --ingestion-job-id $JOB --query ingestionJob.status --output text)
  [ "$S" = COMPLETE ] || [ "$S" = FAILED ] && break; sleep 10
done
aws bedrock-agent get-ingestion-job --knowledge-base-id $KB_ID --data-source-id $DS_ID --ingestion-job-id $JOB \
  --query 'ingestionJob.[status,statistics,failureReasons]' --output json
echo "KB_ID=$KB_ID" > ~/kb.env; echo "DS_ID=$DS_ID" >> ~/kb.env
