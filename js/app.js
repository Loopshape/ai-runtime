/**
 * app.js - WEBTRACON Optimized UI logic (LEGACY ADAPTED)
 */
(() => {
    const consoleEl = document.getElementById('console-output');
    const promptInput = document.getElementById('ai-prompt');
    const actionBtn = document.querySelector('.action-btn');
    const tempRange = document.getElementById('temp-range');
    const tempVal = document.getElementById('temp-val');
    
    let systemConfig = {
        model: 'llama2',
        temperature: 0.7,
        systemDirective: ''
    };

    let evtSource;

    /* ---------------- SSE & Socket Implementation ---------------- */
    function connectSSE() {
        // LEGACY: Disabled for NEXUS Bridge compatibility
        // evtSource = new EventSource('/events');
        // evtSource.onmessage = e => {
        //     const data = JSON.parse(e.data);
        //     handleIncomingEvent(data);
        // };
        // evtSource.onerror = () => {
        //     log('SYSTEM', 'Link interrupted. Re-syncing...', 'var(--neon-red)');
        //     evtSource.close();
        //     setTimeout(connectSSE, 3000);
        // };
        console.log("Legacy SSE connection disabled for NEXUS Bridge.");
    }

    function handleIncomingEvent(data) {
        if (data.type === 'AGENT_ACTIVE') {
            if (window.pulseNode) window.pulseNode(data.agent);
            return;
        }

        const line = document.createElement('div');
        switch (data.type) {
            case 'TOKEN_INJECTION':
                line.innerHTML = `<span style="color:var(--neon-blue)">[${data.agent}]</span> <span style="color:#ccc">${data.response}</span>`;
                break;
            case 'STATUS_STREAM':
                line.innerHTML = `<span style="color:var(--neon-yellow)">[SYSTEM]</span> <span style="color:#aaa">${data.content}</span>`;
                break;
            case 'HEALTH':
                line.innerHTML = `<span style="color:var(--neon-green)">[STATUS] Nexus: ${data.healthy ? 'ONLINE' : 'DEGRADED'}</span>`;
                break;
            default:
                line.textContent = JSON.stringify(data);
        }
        
        consoleEl.appendChild(line);
        consoleEl.scrollTop = consoleEl.scrollHeight;
        if (consoleEl.childElementCount > 100) consoleEl.removeChild(consoleEl.firstChild);
    }

    function log(agent, msg, color = '#ccc') {
        // Use existing console output if available
        if (consoleEl) {
            const line = document.createElement('div');
            line.innerHTML = `<span style="color:${color}">[${agent}]</span> ${msg}`;
            consoleEl.appendChild(line);
            consoleEl.scrollTop = consoleEl.scrollHeight;
        }
    }

    /* ---------------- Command & Config ---------------- */
    window.sendCmd = async (cmd) => {
        log('CMD', `Executing: ${cmd}`, 'var(--neon-red)');
        // Adapted to use new NEXUS endpoint if needed, or keeping legacy for now
        // await fetch('/api/prompt', ...);
    };

    window.saveConfig = () => {
        systemConfig = {
            model: document.getElementById('model-select').value,
            temperature: parseFloat(tempRange.value),
            systemDirective: document.getElementById('system-prompt').value
        };
        log('CONFIG', 'Neural parameters updated.', 'var(--neon-green)');
    };

    window.recallMemory = async () => {
        const query = promptInput.value || '';
        log('SEARCH', `Querying Memory Bank: ${query}...`);
        // Legacy endpoint
        /*
        const res = await fetch('/api/recall', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ query })
        });
        const data = await res.json();
        log('RECALL', `<pre style="font-size:0.8em">${data.history}</pre>`, '#00ff99');
        */
       log('RECALL', 'Memory recall not yet implemented in NEXUS bridge.', '#ffdd00');
    };

    if (tempRange) {
        tempRange.addEventListener('input', (e) => { tempVal.textContent = e.target.value; });
    }

    /* ---------------- Interaction ---------------- */
    async function submitPrompt() {
        // LEGACY: Disabled. NEXUS bridge uses nexusAsk() in index.html
        return;
    }

    // actionBtn.addEventListener('click', submitPrompt);
    // promptInput.addEventListener('keypress', e => { if (e.key === 'Enter') submitPrompt(); });

    /* ---------------- Visualizer (GSAP Optimized) ---------------- */
    const canvas = document.getElementById('agent-graph-legacy'); // Renamed to avoid conflict
    let nodes = [];
    if (canvas) {
        const ctx = canvas.getContext('2d');
        const agents = [
            { name: 'Analyzer', color: '#00ff99' }, { name: 'Reasoner', color: '#00ccff' },
            { name: 'Synthesizer', color: '#ffdd00' }, { name: 'Validator', color: '#ff0055' },
            { name: 'Optimizer', color: '#ff0055' }, { name: 'Integrator', color: '#ffffff' },
            { name: 'Innovator', color: '#00ccff' }, { name: 'Coordinator', color: '#00ff99' }
        ];
        const center = { name: 'CORE', color: '#00ccff', radius: 25, active: 0 };

        function init() {
            canvas.width = canvas.parentElement.offsetWidth;
            canvas.height = canvas.parentElement.offsetHeight;
            const cx = canvas.width / 2, cy = canvas.height / 2;
            const r = Math.min(cx, cy) * 0.7;
            nodes = agents.map((a, i) => ({
                ...a,
                x: cx + Math.cos(i / 8 * Math.PI * 2 - Math.PI / 2) * r,
                y: cy + Math.sin(i / 8 * Math.PI * 2 - Math.PI / 2) * r,
                radius: 15, active: 0
            }));
            nodes.push({ ...center, x: cx, y: cy });
        }

        function draw() {
            ctx.clearRect(0, 0, canvas.width, canvas.height);
            ctx.strokeStyle = 'rgba(255,255,255,0.05)';
            ctx.beginPath();
            const cNode = nodes.find(n => n.name === 'CORE');
            nodes.forEach(n => {
                if (n !== cNode) { ctx.moveTo(cNode.x, cNode.y); ctx.lineTo(n.x, n.y); }
            });
            ctx.stroke();

            nodes.forEach(n => {
                if (n.active > 0) {
                    n.active -= 0.02;
                    ctx.beginPath(); ctx.arc(n.x, n.y, n.radius + n.active * 15, 0, Math.PI * 2);
                    ctx.fillStyle = n.color; ctx.globalAlpha = n.active * 0.3; ctx.fill(); ctx.globalAlpha = 1;
                }
                ctx.beginPath(); ctx.arc(n.x, n.y, n.radius, 0, Math.PI * 2);
                ctx.fillStyle = '#000'; ctx.strokeStyle = n.color; ctx.lineWidth = 2;
                ctx.fill(); ctx.stroke();
                ctx.fillStyle = '#fff'; ctx.font = '9px monospace'; ctx.textAlign = 'center';
                ctx.fillText(n.name, n.x, n.y + 3);
            });
            requestAnimationFrame(draw);
        }

        window.pulseNode = (name) => {
            const n = nodes.find(node => node.name === name) || nodes.find(node => node.name === 'CORE');
            if (n) {
                n.active = 1;
                gsap.to(n, { radius: n.radius + 5, duration: 0.1, yoyo: true, repeat: 1 });
            }
        };

        window.addEventListener('resize', init);
        init(); draw();
    }

    // connectSSE();
})();