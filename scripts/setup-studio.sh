#!/usr/bin/env bash
# ============================================================
# DeepTutor Studio Setup — 3090 Ti (24GB VRAM)
# ============================================================
# Run this script on your studio PC (Linux w/ NVIDIA GPU).
# It installs Ollama, pulls models, clones DeepTutor, and
# starts everything. After this, open the frontend from any
# browser on your network.
#
# Usage:
#   curl -fsSL <raw-url> | bash
#   — or —
#   chmod +x setup-studio.sh && ./setup-studio.sh
# ============================================================

set -euo pipefail

# -----------------------------------------------------------
# Config — edit these if needed
# -----------------------------------------------------------
DEEPTUTOR_DIR="$HOME/DeepTutor"
BACKEND_PORT=8001
FRONTEND_PORT=3782
PYTHON_VERSION="3.11"

# Models — based on real-world reliability for agent/RAG workloads
LLM_MODEL="mistral-small3.1:24b"       # Best reliability for tool calling + 128K context
LLM_FALLBACK="qwen3:14b"               # Fast fallback
EMBEDDING_MODEL="nomic-embed-text"      # Proven, lightweight, 768 dims
# Upgrade embedding to qwen3-embedding later if you want (needs ~5GB extra)

# -----------------------------------------------------------
# Colors
# -----------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
fail()    { echo -e "${RED}[FAIL]${NC} $*"; exit 1; }

# -----------------------------------------------------------
# Pre-flight checks
# -----------------------------------------------------------
echo -e "\n${BOLD}========================================${NC}"
echo -e "${BOLD}  DeepTutor Studio Setup (3090 Ti)${NC}"
echo -e "${BOLD}========================================${NC}\n"

info "Checking system..."

# Check NVIDIA GPU
if command -v nvidia-smi &>/dev/null; then
    GPU_NAME=$(nvidia-smi --query-gpu=name --format=csv,noheader,nounits | head -1)
    GPU_VRAM=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits | head -1)
    success "GPU: $GPU_NAME (${GPU_VRAM} MiB)"
else
    fail "nvidia-smi not found. Install NVIDIA drivers first."
fi

# Check Python
if command -v "python${PYTHON_VERSION}" &>/dev/null; then
    PYTHON_BIN="python${PYTHON_VERSION}"
elif command -v python3 &>/dev/null; then
    PY_VER=$(python3 -c "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')")
    if [[ $(echo "$PY_VER >= 3.11" | bc -l 2>/dev/null || python3 -c "print(1 if tuple(map(int,'$PY_VER'.split('.'))) >= (3,11) else 0)") == "1" ]]; then
        PYTHON_BIN="python3"
    else
        fail "Python >= 3.11 required. Found $PY_VER. Install with: sudo apt install python3.11 python3.11-venv"
    fi
else
    fail "Python 3 not found. Install with: sudo apt install python3.11 python3.11-venv"
fi
success "Python: $($PYTHON_BIN --version)"

# Check Node.js
if command -v node &>/dev/null; then
    success "Node.js: $(node --version)"
else
    warn "Node.js not found. Installing via nvm..."
    curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash
    export NVM_DIR="$HOME/.nvm"
    [ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
    nvm install --lts
    success "Node.js: $(node --version)"
fi

# Check git
command -v git &>/dev/null || fail "git not found. Install with: sudo apt install git"

# -----------------------------------------------------------
# Step 1: Install Ollama
# -----------------------------------------------------------
echo -e "\n${BOLD}--- Step 1: Ollama ---${NC}\n"

if command -v ollama &>/dev/null; then
    success "Ollama already installed: $(ollama --version 2>/dev/null || echo 'unknown version')"
else
    info "Installing Ollama..."
    curl -fsSL https://ollama.com/install.sh | sh
    success "Ollama installed"
fi

# Ensure Ollama is running and listening on all interfaces
info "Starting Ollama (binding to 0.0.0.0 for network access)..."

# Stop any existing instance
systemctl is-active --quiet ollama 2>/dev/null && sudo systemctl stop ollama || true
pkill -f "ollama serve" 2>/dev/null || true
sleep 1

# Create systemd override for network binding (persistent across reboots)
if systemctl list-unit-files ollama.service &>/dev/null 2>&1; then
    sudo mkdir -p /etc/systemd/system/ollama.service.d
    sudo tee /etc/systemd/system/ollama.service.d/override.conf > /dev/null <<'UNIT'
[Service]
Environment="OLLAMA_HOST=0.0.0.0"
UNIT
    sudo systemctl daemon-reload
    sudo systemctl enable ollama
    sudo systemctl start ollama
    sleep 2
    success "Ollama running via systemd (0.0.0.0:11434)"
else
    # No systemd — run directly in background
    OLLAMA_HOST=0.0.0.0 nohup ollama serve > /tmp/ollama.log 2>&1 &
    sleep 3
    success "Ollama running in background (0.0.0.0:11434)"
fi

# Verify Ollama is responding
if curl -sf http://localhost:11434/api/tags > /dev/null 2>&1; then
    success "Ollama API responding"
else
    fail "Ollama is not responding on port 11434. Check logs: journalctl -u ollama"
fi

# -----------------------------------------------------------
# Step 2: Pull models
# -----------------------------------------------------------
echo -e "\n${BOLD}--- Step 2: Pulling Models ---${NC}\n"

info "Pulling $LLM_MODEL (this may take 10-20 min on first run)..."
ollama pull "$LLM_MODEL"
success "$LLM_MODEL ready"

info "Pulling $LLM_FALLBACK..."
ollama pull "$LLM_FALLBACK"
success "$LLM_FALLBACK ready"

info "Pulling $EMBEDDING_MODEL..."
ollama pull "$EMBEDDING_MODEL"
success "$EMBEDDING_MODEL ready"

echo ""
info "Installed models:"
ollama list

# -----------------------------------------------------------
# Step 3: Clone & install DeepTutor
# -----------------------------------------------------------
echo -e "\n${BOLD}--- Step 3: DeepTutor ---${NC}\n"

if [ -d "$DEEPTUTOR_DIR/.git" ]; then
    info "DeepTutor already cloned at $DEEPTUTOR_DIR — pulling latest..."
    cd "$DEEPTUTOR_DIR"
    git pull --ff-only || warn "Could not fast-forward. Continuing with current version."
else
    info "Cloning DeepTutor..."
    git clone --depth 1 https://github.com/HKUDS/DeepTutor.git "$DEEPTUTOR_DIR"
    cd "$DEEPTUTOR_DIR"
    success "Cloned to $DEEPTUTOR_DIR"
fi

# Python venv
if [ -d ".venv" ]; then
    info "Python venv exists — activating..."
else
    info "Creating Python venv..."
    $PYTHON_BIN -m venv .venv
fi
source .venv/bin/activate
pip install --upgrade pip -q

info "Installing Python dependencies (server)..."
pip install -r requirements/server.txt -q
pip install -e . -q
success "Python dependencies installed"

# Frontend
info "Installing frontend dependencies..."
cd web
npm install --silent 2>/dev/null || npm install
cd ..
success "Frontend dependencies installed"

# -----------------------------------------------------------
# Step 4: Configure .env
# -----------------------------------------------------------
echo -e "\n${BOLD}--- Step 4: Configuration ---${NC}\n"

# Get this machine's LAN IP
LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}' || ip route get 1.1.1.1 | awk '{print $7; exit}' 2>/dev/null || echo "localhost")

info "Detected LAN IP: $LAN_IP"

cat > "$DEEPTUTOR_DIR/.env" <<ENV
# ============================================
# DeepTutor — Local Ollama Configuration
# Generated by setup-studio.sh on $(date -Iseconds)
# ============================================

# Ports
BACKEND_PORT=${BACKEND_PORT}
FRONTEND_PORT=${FRONTEND_PORT}

# LLM — Mistral Small 3.1 via local Ollama
LLM_BINDING=ollama
LLM_MODEL=${LLM_MODEL}
LLM_API_KEY=
LLM_HOST=http://localhost:11434/v1
LLM_API_VERSION=

# Embedding — Nomic via local Ollama
EMBEDDING_BINDING=ollama
EMBEDDING_MODEL=${EMBEDDING_MODEL}
EMBEDDING_API_KEY=
EMBEDDING_HOST=http://localhost:11434/v1
EMBEDDING_DIMENSION=768
EMBEDDING_API_VERSION=

# Web Search — DuckDuckGo (free, no key needed)
SEARCH_PROVIDER=
SEARCH_API_KEY=
SEARCH_BASE_URL=

# Remote access — so your Mac's browser can reach the backend
NEXT_PUBLIC_API_BASE_EXTERNAL=http://${LAN_IP}:${BACKEND_PORT}
NEXT_PUBLIC_API_BASE=http://localhost:${BACKEND_PORT}

# Security
DISABLE_SSL_VERIFY=false
ENV

success ".env written"
cat "$DEEPTUTOR_DIR/.env"

# -----------------------------------------------------------
# Step 5: Open firewall ports (if ufw is active)
# -----------------------------------------------------------
echo -e "\n${BOLD}--- Step 5: Firewall ---${NC}\n"

if command -v ufw &>/dev/null && sudo ufw status | grep -q "active"; then
    info "Opening ports ${BACKEND_PORT}, ${FRONTEND_PORT}, 11434..."
    sudo ufw allow "${BACKEND_PORT}/tcp" comment "DeepTutor backend" 2>/dev/null || true
    sudo ufw allow "${FRONTEND_PORT}/tcp" comment "DeepTutor frontend" 2>/dev/null || true
    sudo ufw allow "11434/tcp" comment "Ollama API" 2>/dev/null || true
    success "Firewall rules added"
else
    info "ufw not active — skipping firewall config"
fi

# -----------------------------------------------------------
# Step 6: Preload the primary model into GPU
# -----------------------------------------------------------
echo -e "\n${BOLD}--- Step 6: Preload Model ---${NC}\n"

info "Preloading $LLM_MODEL into GPU memory..."
curl -sf http://localhost:11434/api/generate -d "{\"model\": \"$LLM_MODEL\", \"keep_alive\": -1}" > /dev/null 2>&1 &
sleep 3

# Verify model is loaded
if ollama ps 2>/dev/null | grep -q "$LLM_MODEL"; then
    success "Model loaded in GPU"
    ollama ps
else
    warn "Model may still be loading. Check with: ollama ps"
fi

# -----------------------------------------------------------
# Step 7: Create convenience scripts
# -----------------------------------------------------------
echo -e "\n${BOLD}--- Step 7: Convenience Scripts ---${NC}\n"

# Start script
cat > "$DEEPTUTOR_DIR/start.sh" <<'START'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source .venv/bin/activate

echo "Starting DeepTutor..."
echo "  Backend:  http://localhost:${BACKEND_PORT:-8001}"
echo "  Frontend: http://localhost:${FRONTEND_PORT:-3782}"

# Ensure Ollama is running
if ! curl -sf http://localhost:11434/api/tags > /dev/null 2>&1; then
    echo "Starting Ollama..."
    OLLAMA_HOST=0.0.0.0 nohup ollama serve > /tmp/ollama.log 2>&1 &
    sleep 3
fi

python scripts/start_web.py
START
chmod +x "$DEEPTUTOR_DIR/start.sh"

# Stop script
cat > "$DEEPTUTOR_DIR/stop.sh" <<'STOP'
#!/usr/bin/env bash
echo "Stopping DeepTutor processes..."
pkill -f "deeptutor.api.run_server" 2>/dev/null || true
pkill -f "next dev" 2>/dev/null || true
echo "Done. (Ollama left running — stop with: sudo systemctl stop ollama)"
STOP
chmod +x "$DEEPTUTOR_DIR/stop.sh"

success "Created start.sh and stop.sh"

# -----------------------------------------------------------
# Done
# -----------------------------------------------------------
echo ""
echo -e "${BOLD}========================================${NC}"
echo -e "${GREEN}${BOLD}  Setup Complete!${NC}"
echo -e "${BOLD}========================================${NC}"
echo ""
echo -e "  ${BOLD}Studio PC${NC}"
echo -e "    LAN IP:     ${CYAN}${LAN_IP}${NC}"
echo -e "    Ollama:     http://${LAN_IP}:11434"
echo -e "    Backend:    http://${LAN_IP}:${BACKEND_PORT}"
echo -e "    Frontend:   http://${LAN_IP}:${FRONTEND_PORT}"
echo ""
echo -e "  ${BOLD}Models loaded${NC}"
echo -e "    LLM:        ${LLM_MODEL}"
echo -e "    Fallback:   ${LLM_FALLBACK}"
echo -e "    Embedding:  ${EMBEDDING_MODEL}"
echo ""
echo -e "  ${BOLD}To start DeepTutor:${NC}"
echo -e "    cd $DEEPTUTOR_DIR && ./start.sh"
echo ""
echo -e "  ${BOLD}From your Mac:${NC}"
echo -e "    Open ${CYAN}http://${LAN_IP}:${FRONTEND_PORT}${NC} in your browser"
echo ""
echo -e "  ${BOLD}Or point your Mac's DeepTutor .env at this box:${NC}"
echo -e "    LLM_HOST=http://${LAN_IP}:11434/v1"
echo -e "    EMBEDDING_HOST=http://${LAN_IP}:11434/v1"
echo ""
echo -e "  ${BOLD}Useful commands:${NC}"
echo -e "    ollama ps              — see loaded models"
echo -e "    ollama list            — see all pulled models"
echo -e "    ./stop.sh              — stop DeepTutor"
echo -e "    ollama pull qwen3:30b-a3b  — try a different model later"
echo ""
echo -e "  ${BOLD}Want to start now?${NC}"
echo -e "    cd $DEEPTUTOR_DIR && ./start.sh"
echo ""
