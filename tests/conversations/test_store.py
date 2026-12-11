import json
import os
import tempfile
import unittest

from dashboard import conversations


class ConversationStoreTests(unittest.TestCase):
    def test_channels_keep_worker_and_client_history_separate(self):
        with tempfile.TemporaryDirectory() as root:
            item = conversations.create_conversation(root, "CLIENT-1", "noah")
            self.assertTrue(item["conversationId"].startswith("CONV-"))
            thread = os.path.join(root, "runtime", "threads", "CLIENT-1", f"NOAH--{item['conversationId']}.jsonl")
            os.makedirs(os.path.dirname(thread), exist_ok=True)
            with open(thread, "w", encoding="utf-8") as stream:
                stream.write(json.dumps({"taskId": "TASK-1", "ts": "2026-01-01T00:00:00Z", "request": "Salut", "answer": "Bonjour", "files": ["note.txt"]}) + "\n")

            self.assertTrue(conversations.conversation_exists(root, "CLIENT-1", "noah", item["conversationId"]))
            self.assertFalse(conversations.conversation_exists(root, "CLIENT-2", "noah", item["conversationId"]))
            self.assertFalse(conversations.conversation_exists(root, "CLIENT-1", "alex", item["conversationId"]))
            self.assertEqual(conversations.read_messages(root, "CLIENT-1", "noah", item["conversationId"])[0]["files"], [{"filename": "note.txt"}])

    def test_rename_delete_and_legacy_history(self):
        with tempfile.TemporaryDirectory() as root:
            item = conversations.create_conversation(root, "CLIENT-1", "alex")
            renamed = conversations.rename_conversation(root, "CLIENT-1", "alex", item["conversationId"], "Projet Alpha")
            self.assertEqual(renamed["title"], "Projet Alpha")
            thread = os.path.join(root, "runtime", "threads", "CLIENT-1", f"ALEX--{item['conversationId']}.jsonl")
            os.makedirs(os.path.dirname(thread), exist_ok=True)
            archive = os.path.splitext(thread)[0] + ".archive-20260101000000.jsonl"
            with open(archive, "w", encoding="utf-8") as stream:
                stream.write("archive\n")
            self.assertTrue(conversations.delete_conversation(root, "CLIENT-1", "alex", item["conversationId"]))
            self.assertFalse(os.path.exists(archive))

            legacy = os.path.join(root, "runtime", "threads", "CLIENT-1", "ALEX.jsonl")
            with open(legacy, "w", encoding="utf-8") as stream:
                stream.write("legacy\n")
            self.assertEqual(conversations.list_conversations(root, "CLIENT-1", "alex")[0]["conversationId"], "legacy")
            self.assertFalse(conversations.delete_conversation(root, "CLIENT-1", "alex", "legacy"))

    def test_exchange_trace_keeps_each_peer_and_failure_status(self):
        with tempfile.TemporaryDirectory() as root:
            item = conversations.create_conversation(root, "CLIENT-1", "noah")
            thread = os.path.join(root, "runtime", "threads", "CLIENT-1", f"NOAH--{item['conversationId']}.jsonl")
            os.makedirs(os.path.dirname(thread), exist_ok=True)
            entry = {"taskId": "TASK-PARENT", "ts": "2026-01-01T00:00:00Z", "request": "Prepare le site", "answer": "Voici la synthese",
                     "delegations": [{"workerId": "lea", "taskId": "TASK-LEA", "objective": "Creer la maquette", "answer": "Maquette livree", "status": "SUCCESS"},
                                     {"workerId": "lucas", "taskId": "TASK-LUCAS", "objective": "Verifier le code", "answer": "Le relais a echoue", "status": "ERROR"}]}
            with open(thread, "w", encoding="utf-8") as stream:
                stream.write(json.dumps(entry) + "\n")
            relays = conversations.read_messages(root, "CLIENT-1", "noah", item["conversationId"])[0]["delegations"]
            self.assertEqual([(x["workerId"], x["status"]) for x in relays], [("lea", "SUCCESS"), ("lucas", "ERROR")])


if __name__ == "__main__":
    unittest.main()
