#!/bin/bash

# Exit immediately if a command exits with a non-zero status
set -e

if [ -f "license.txt" ]; then
    export SPECMATIC_LICENSE_KEY=$(cat license.txt)
    echo -e "\033[1;33m[INFO] Exported SPECMATIC_LICENSE_KEY from license.txt\033[0m"
fi

echo "=========================================================="
echo " 1. Running Spectral Lint on API Contract"
echo "=========================================================="
# Use npx to run Spectral without requiring global installation
npx @stoplight/spectral-cli lint api_specs/api_spec.yaml

echo ""
echo "=========================================================="
echo " 1.5. Checking Backward Compatibility"
echo "=========================================================="
# Specmatic compares the local spec changes against the version committed in Git.
docker run --rm -v "${PWD}:/usr/src/app" -v "${PWD}/.git:/usr/src/app/.git" specmatic/specmatic backward-compatibility-check api_specs/api_spec.yaml

echo ""
echo "=========================================================="
echo " 2. Validating Specmatic Examples"
echo "=========================================================="
# Validate the examples against the contract using the Specmatic Docker image
docker run --rm -v "${PWD}:/usr/src/app" -e SPECMATIC_LICENSE_KEY="$SPECMATIC_LICENSE_KEY" specmatic/specmatic examples validate --contract-file=api_specs/api_spec.yaml --examples-dir=api_specs/api_spec_examples

echo "=========================================================="
echo " 3. Starting Live Backend & Running Contract Tests"
echo "=========================================================="
# Start the backend in the background
echo "Starting FastAPI backend..."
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

echo "Waiting for backend to initialize..."
RETRY_COUNT=0
MAX_RETRIES=30
while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
    echo "Checking backend status...$RETRY_COUNT"
    if curl -s -o /dev/null -f http://localhost:8000/docs; then
        echo "✅ Backend is up and running!"
        break
    else
        sleep 2
        RETRY_COUNT=$((RETRY_COUNT+1))
    fi
done

if [ $RETRY_COUNT -eq $MAX_RETRIES ]; then
    echo "❌ Backend failed to start in time!"
    kill $BACKEND_PID
    exit 1
fi

echo "Running Specmatic Contract Tests against Live Backend..."
# We use docker compose so it picks up the 'network_mode: host' settings properly
docker compose --profile test run -e SPECMATIC_LICENSE_KEY="$SPECMATIC_LICENSE_KEY" --rm test --testBaseURL=http://localhost:8000

echo "Stopping Backend..."
kill $BACKEND_PID

echo ""
echo "=========================================================="
echo " 4. Starting Mock Server & Verifying Mock"
echo "=========================================================="
echo "Spinning up Specmatic Mock (Stub) Server on port 9000..."
# We use docker compose so it runs in background and maps ports properly
docker compose --profile stub up -d stub

echo "Waiting for Mock Server to initialize..."
RETRY_COUNT=0
while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
    HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:9000/ || echo "000")
    if [ "$HTTP_CODE" = "200" ] || [ "$HTTP_CODE" = "404" ] || [ "$HTTP_CODE" = "400" ]; then
        echo "✅ Mock Server is up and running!"
        break
    else
        sleep 2
        RETRY_COUNT=$((RETRY_COUNT+1))
    fi
done

if [ $RETRY_COUNT -eq $MAX_RETRIES ]; then
    echo "❌ Mock Server failed to start in time!"
    docker compose --profile stub down
    exit 1
fi

echo "Running Tests against the Mock (Sanity Check)..."
# The test container runs test and points to the stub server running on port 9000 via docker network
docker compose --profile test run -e SPECMATIC_LICENSE_KEY="$SPECMATIC_LICENSE_KEY" --rm test --testBaseURL=http://stub:9000

echo "Tearing down Mock Server..."
docker compose --profile stub down

echo "=========================================================="
echo " 🎉 CI Pipeline Completed Successfully!"
echo "=========================================================="
