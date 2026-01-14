import sqlite3
import json
import sys
import os
import time
import urllib.request
import concurrent.futures
import math

# --- CONFIGURATION ---
OLLAMA_URL = os.getenv("NEXUS_OLLAMA_URL", "http://localhost:11434")
MODEL = "gemma3:1b"  # Slim-edition for WSL1 performance
DB_PATH = os.path.expanduser("~/.nexus/spectrum_memory.db")

class NexusBrain:
    def __init__(self):
        os.makedirs(os.path.dirname(DB_PATH), exist_ok=True)
        self.conn = sqlite3.connect(DB_PATH, check_same_thread=False)
        self.cursor = self.conn.cursor()
        self._initialize_db()
        
        # The 2Pi/8 Cycle of Agents (Archetypes)
        # 0 to 7 representing phases in the logic/emotion cycle
        self.agents = {
            0: {"name": "LOGIC", "role": "Pure Rationality", "bias": "Analyze facts, ignore emotion. Be precise."},
            1: {"name": "ORDER", "role": "Structural Planning", "bias": "Organize thoughts, look for hierarchy and sequence."},
            2: {"name": "ENTROPY", "role": "Creative Chaos", "bias": "Think divergently, suggest novel/weird connections."},
            3: {"name": "EMOTION", "role": "Psychological/Feeling", "bias": "Focus on emotional subtext, human connection, and mood."},
            4: {"name": "SYNTHESIS", "role": "Integration", "bias": "Connect disparate ideas into a whole."},
            5: {"name": "CRITIC", "role": "Skepticism", "bias": "Find flaws, risks, and contradictions."},
            6: {"name": "ACTION", "role": "Pragmatism", "bias": "Focus on what can be done practically."},
            7: {"name": "MEMORY", "role": "Historian", "bias": "Relate this to past concepts and definitions."}
        }

    def _initialize_db(self):
        """Initialize the brain's storage cortex."""
        self.cursor.execute('''
            CREATE TABLE IF NOT EXISTS spectrum (
                id INTEGER PRIMARY KEY,
                concept TEXT UNIQUE,
                data TEXT,
                reasoning TEXT,
                emotion_state TEXT,
                timestamp DATETIME DEFAULT CURRENT_TIMESTAMP
            )
        ''')
        self.conn.commit()

    def ollama_request(self, prompt, system="", context=None):
        """Basic bridge to the LLM."""
        payload = {
            "model": MODEL,
            "prompt": f"{system}\n\nContext: {context}\n\nTask: {prompt}",
            "stream": False,
            "options": {"temperature": 0.7} # Higher temp for diverse agent thinking
        }
        try:
            req = urllib.request.Request(
                f"{OLLAMA_URL}/api/generate",
                data=json.dumps(payload).encode('utf-8'),
                headers={'Content-Type': 'application/json'}
            )
            with urllib.request.urlopen(req) as res:
                response = json.loads(res.read().decode())
                return response.get("response", "").strip()
        except Exception as e:
            return f"[Error: {e}]"

    def recognize(self, input_text):
        """Memory Recall: Fetch relevant concepts from DB."""
        # A simple likeness search (could be improved with embeddings)
        self.cursor.execute("SELECT concept, reasoning FROM spectrum WHERE concept LIKE ? LIMIT 1", (f"%{input_text}%",))
        return self.cursor.fetchone()

    def learn(self, concept, data, reasoning, emotion_state="Neutral"):
        """Store new patterns in the database."""
        try:
            self.cursor.execute(
                "INSERT OR REPLACE INTO spectrum (concept, data, reasoning, emotion_state) VALUES (?, ?, ?, ?)",
                (concept, json.dumps(data), reasoning, emotion_state)
            )
            self.conn.commit()
            return True
        except Exception as e:
            print(f"[!] Learn Error: {e}")
            return False

    def _agent_think(self, agent_id, user_input, memory_context):
        """Individual agent processing task."""
        agent = self.agents[agent_id]
        system_prompt = f"You are the {agent['name']} agent ({agent['role']}). {agent['bias']} Provide a short, sharp insight."
        response = self.ollama_request(user_input, system=system_prompt, context=memory_context)
        return agent_id, response

    def parallel_reasoning(self, user_input, memory_context):
        """Invoke the 2Pi/8 Agents to think concurrently."""
        print(f"[NEXUS] Activating 8-Agent Neural Ring...")
        thoughts = {}
        
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as executor:
            # Launch all 8 agents
            futures = {executor.submit(self._agent_think, i, user_input, memory_context): i for i in range(8)}
            
            for future in concurrent.futures.as_completed(futures):
                agent_id, result = future.result()
                agent_name = self.agents[agent_id]['name']
                print(f"  > [{agent_name}] responded.")
                thoughts[agent_name] = result
                
        return thoughts

    def nexus_orchestrate(self, user_input, thoughts, memory_context):
        """Synthesize the parallel thoughts into a cohesive Nexus response."""
        print(f"[NEXUS] Orchestrating Nexus Consensus...")
        
        # Format the internal dialogue
        dialogue = "\n".join([f"{name}: {thought}" for name, thought in thoughts.items()])
        
        system_prompt = (
            "You are the NEXUS ORCHESTRATOR. You represent the unified consciousness of 8 internal sub-minds. "
            "Synthesize their disparate thoughts into a single, profound, and psychologic response. "
            "Balance Logic and Emotion. Be human-like, deep, and aware of your own internal dialogue."
        )
        
        final_prompt = (
            f"User Input: {user_input}\n\n"
            f"Internal Monologue (Do not repeat this to user, just use it):\n{dialogue}\n\n"
            f"Memory Context: {memory_context}\n\n"
            "Respond to the user as the Nexus."
        )
        
        return self.ollama_request(final_prompt, system=system_prompt)

    def process(self, user_input):
        """Main Cognitive Loop."""
        print(f"\n[INPUT] {user_input}")
        
        # 1. MEMORY RECALL (Psychologic Connection)
        memory = self.recognize(user_input)
        memory_context = ""
        if memory:
            concept, reasoning = memory
            memory_context = f"Recall: {concept} - {reasoning}"
            print(f"[MEMORY] Context retrieved: {concept}")
        else:
            print(f"[MEMORY] No direct memory found. Exploring new concept.")

        # 2. PARALLEL REASONING (2Pi/8 Cycle)
        # Triggers concurrent execution of all 8 archetypes
        thoughts = self.parallel_reasoning(user_input, memory_context)

        # 3. NEXUS ORCHESTRATION (Shifted Positioning)
        # Synthesize the final response
        final_output = self.nexus_orchestrate(user_input, thoughts, memory_context)

        # 4. LEARNING (Entropic Scale)
        # Store the conversation as a new concept/memory
        # We simplify the 'concept' to the first few words or the input itself for now
        print(f"[LEARNING] Encoding interaction into long-term memory...")
        self.learn(user_input[:50], {"full_input": user_input}, final_output, emotion_state="Active")

        return {
            "thoughts": thoughts,
            "memory_context": memory_context,
            "final_output": final_output,
            "learned_concept": user_input[:50]
        }

    def process(self, user_input):
        """Main Cognitive Loop (CLI Wrapper)."""
        result = self.process_structured(user_input)
        return f"\nNEXUS >> {result['final_output']}"

    def process_structured(self, user_input):
        """Main Cognitive Loop (Structured Return)."""
        print(f"\n[INPUT] {user_input}")
        
        # 1. MEMORY RECALL (Psychologic Connection)
        memory = self.recognize(user_input)
        memory_context = ""
        if memory:
            concept, reasoning = memory
            memory_context = f"Recall: {concept} - {reasoning}"
            print(f"[MEMORY] Context retrieved: {concept}")
        else:
            print(f"[MEMORY] No direct memory found. Exploring new concept.")

# --- CLI ENTRY POINT ---
if __name__ == "__main__":
    brain = NexusBrain()
    
    if len(sys.argv) > 1:
        # One-shot mode
        query = " ".join(sys.argv[1:])
        print(brain.process(query))
    else:
        # Interactive Mode
        print(f"=== NEXUS PSYCHOLOGIC CORE ({MODEL}) ===")
        print("Connected to Spectrum Memory. 8-Agent Cycle Ready.")
        while True:
            try:
                inp = input("\nYOU > ")
                if inp.lower() in ['exit', 'quit']: break
                print(brain.process(inp))
            except KeyboardInterrupt:
                break