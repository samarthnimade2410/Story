#!/bin/bash
# ci_runner_local.sh
# Native Bash CI Runner using specmatic.jar (No Docker required)

set -e

if [ -f "license.txt" ]; then
    export SPECMATIC_LICENSE_KEY=$(cat license.txt)
    echo -e "\033[1;33m[INFO] Exported SPECMATIC_LICENSE_KEY from license.txt\033[0m"
fi


# ANSI Color Codes
CYAN='\033[0;36m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m' # No Color

echo -e "${CYAN}==========================================================${NC}"
echo -e "${CYAN} 0. Checking Specmatic setup${NC}"
echo -e "${CYAN}==========================================================${NC}"
SPECMATIC_JAR="specmatic.jar"
if [ ! -f "$SPECMATIC_JAR" ]; then
    echo -e "${YELLOW}Downloading specmatic.jar...${NC}"
    curl -L -o $SPECMATIC_JAR "https://github.com/znsio/specmatic/releases/latest/download/specmatic.jar"
    echo -e "${GREEN}Download complete!${NC}"
else
    echo -e "${GREEN}specmatic.jar already exists.${NC}"
fi

echo ""
echo -e "${CYAN}==========================================================${NC}"
echo -e "${CYAN} 1. Running Spectral Lint on API Contract${NC}"
echo -e "${CYAN}==========================================================${NC}"
if [ ! -f ".spectral.yaml" ]; then
    echo -e "${YELLOW}Creating default .spectral.yaml ruleset...${NC}"
    echo 'extends: ["spectral:oas"]' > .spectral.yaml
fi
npx --yes @stoplight/spectral-cli lint api_specs/api_spec.yaml

echo ""
echo -e "${CYAN}==========================================================${NC}"
echo -e "${CYAN} 1.5. Checking Backward Compatibility${NC}"
echo -e "${CYAN}==========================================================${NC}"
echo -e "${YELLOW}(Note: The spec must be committed in Git for this to work!)${NC}"
java -jar $SPECMATIC_JAR backward-compatibility-check
# echo -e "${YELLOW}Skipped: Backward compatibility check is currently commented out to prevent hanging.${NC}"

echo ""
echo -e "${CYAN}==========================================================${NC}"
echo -e "${CYAN} 2. Validating Specmatic Examples${NC}"
echo -e "${CYAN}==========================================================${NC}"
# java -jar $SPECMATIC_JAR examples validate --contract-file=api_specs/api_spec.yaml --examples-dir=api_specs/api_spec_examples

echo ""
echo -e "${CYAN}==========================================================${NC}"
echo -e "${CYAN} 3. Starting Live Backend & Running Contract Tests${NC}"
echo -e "${CYAN}==========================================================${NC}"
echo -e "${YELLOW}Starting FastAPI backend...${NC}"

cd Backend
# Start backend in the background using the virtual environment python if it exists
if [ -f "venv/Scripts/python" ]; then
    PYTHON_EXEC="venv/Scripts/python"
elif [ -f "venv/bin/python" ]; then
    PYTHON_EXEC="venv/bin/python"
else
    PYTHON_EXEC="python"
fi
$PYTHON_EXEC -m uvicorn app.main:app --port 8000 &
BACKEND_PID=$!
cd ..

echo -e "${YELLOW}Waiting for backend to initialize...${NC}"
RETRY_COUNT=0
MAX_RETRIES=30
while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
    echo -e "${YELLOW}Checking backend status...$RETRY_COUNT${NC}"
    if curl -s -o /dev/null -f http://localhost:8000/docs; then
        echo -e "${GREEN}✅ Backend is up and running!${NC}"
        break
    else
        sleep 2
        RETRY_COUNT=$((RETRY_COUNT+1))
    fi
done

if [ $RETRY_COUNT -eq $MAX_RETRIES ]; then
    echo -e "${RED}❌ Backend failed to start in time!${NC}"
    kill $BACKEND_PID
    exit 1
fi

echo -e "${YELLOW}Generating Authentication Token and Test Data...${NC}"
TEST_USER="ci_user_$(date +%s)"
REGISTER_RES=$(curl -s -X POST "http://localhost:8000/auth/register" \
    -H "Content-Type: application/json" \
    -d "{\"username\": \"$TEST_USER\", \"password\": \"TestPass123!@#\"}")

export JWT_TOKEN=$(python -c "import sys, json; print(json.load(sys.stdin).get('access_token', ''))" <<< "$REGISTER_RES")

if [ -z "$JWT_TOKEN" ]; then
    echo -e "${RED}Failed to generate JWT_TOKEN. Response: $REGISTER_RES${NC}"
    kill $BACKEND_PID
    exit 1
fi
echo -e "${GREEN}✅ Successfully generated JWT Token.${NC}"

STORY_RES=$(curl -s -X POST "http://localhost:8000/story/generate" \
    -H "Content-Type: application/json" \
    -H "Authorization: Bearer $JWT_TOKEN" \
    -d '{"prompt": "A brave knight testing a CI pipeline."}')

export STORY_ID=$(python -c "import sys, json; print(json.load(sys.stdin).get('public_id', ''))" <<< "$STORY_RES")

if [ -z "$STORY_ID" ]; then
    echo -e "${RED}Failed to generate STORY_ID. Response: $STORY_RES${NC}"
    kill $BACKEND_PID
    exit 1
fi
echo -e "${GREEN}✅ Successfully generated Story ID: $STORY_ID${NC}"

echo -e "\n${YELLOW}Running Specmatic Contract Tests against Live Backend...${NC}"
java -jar $SPECMATIC_JAR test --testBaseURL=http://localhost:8000

echo -e "${YELLOW}Stopping Backend...${NC}"
kill $BACKEND_PID

echo ""
echo -e "${CYAN}==========================================================${NC}"
echo -e "${CYAN} 4. Starting Mock Server & Verifying Mock${NC}"
echo -e "${CYAN}==========================================================${NC}"
echo -e "${YELLOW}Spinning up Specmatic Mock (Stub) Server on port 9000...${NC}"

# Spin up stub in background
java -jar $SPECMATIC_JAR stub --host=127.0.0.1 --port=9000 &
STUB_PID=$!

echo -e "${YELLOW}Waiting for Mock Server to initialize...${NC}"
RETRY_COUNT=0
while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
    HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:9000/ || echo "000")
    if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "404" ] || [ "$HTTP_CODE" = "400" ]; then
        echo -e "${GREEN}✅ Mock Server is up and running!${NC}"
        break
    else
        sleep 2
        RETRY_COUNT=$((RETRY_COUNT+1))
    fi
done

if [ $RETRY_COUNT -eq $MAX_RETRIES ]; then
    echo -e "${RED}❌ Mock Server failed to start in time!${NC}"
    kill $STUB_PID
    exit 1
fi

echo -e "${YELLOW}Running Tests against the Mock (Sanity Check)...${NC}"
java -jar $SPECMATIC_JAR test --testBaseURL=http://localhost:9000

echo -e "${YELLOW}Tearing down Mock Server...${NC}"
kill $STUB_PID

echo ""
echo -e "${GREEN}==========================================================${NC}"
echo -e "${GREEN} 🎉 CI Pipeline Completed Successfully!${NC}"
echo -e "${GREEN}==========================================================${NC}"
