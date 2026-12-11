from pathlib import Path
import subprocess
import unittest


class DockerPortMappingTests(unittest.TestCase):
    def test_shell_contract(self):
        subprocess.run(
            ["bash", str(Path(__file__).with_name("test-docker-port-mapping.sh"))],
            check=True,
        )


if __name__ == "__main__":
    unittest.main()
