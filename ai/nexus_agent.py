#!/usr/bin/env python3

import sys
import os
from nexus_brain import NexusBrain

# Robust stdout for UTF-8
if sys.stdout.encoding != 'utf-8':
    import io
    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding='utf-8')

class NexusAgent:
    def __init__(self):
        # Initialize the Psychologic Brainstructure
        self.brain = NexusBrain()

    def robust_input(self, prompt):
        """ADAPT: Handle encoding issues"""
        try:
            return input(prompt)
        except UnicodeDecodeError:
            print("\n[!] Input Encoding Error. Switching to binary buffer...")
            return sys.stdin.buffer.readline().decode('utf-8', errors='replace').strip()

    def run_loop(self):
        print(f"=== NEXUS AGENT ONLINE ===")
        print("Connected to 2Pi/8 Psychologic Core.")
        print("Type 'exit' to quit.")

        while True:
            try:
                raw_input = self.robust_input("\nUSER > ")
                if not raw_input: continue
                if raw_input.lower() in ['exit', 'quit']: break

                # Delegate all reasoning to the Psychologic Brain
                response = self.brain.process(raw_input)
                print(response)

            except KeyboardInterrupt:
                break
        print("\n[SHUTDOWN] Session ended.")

if __name__ == "__main__":
    agent = NexusAgent()
    agent.run_loop()