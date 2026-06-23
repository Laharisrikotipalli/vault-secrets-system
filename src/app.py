import os
import time
import sys

CONFIG_PATH = "/vault/secrets/config.txt"
DB_CONFIG_PATH = "/vault/secrets/database-config.txt"


def parse_kv_file(path):
    data = {}
    with open(path, "r") as f:
        for line in f:
            line = line.strip()
            if not line or "=" not in line:
                continue
            key, value = line.split("=", 1)
            data[key] = value
    return data


def wait_for_file(path, timeout=60):
    waited = 0
    while not os.path.exists(path):
        if waited >= timeout:
            raise TimeoutError(f"Timed out waiting for {path}")
        time.sleep(2)
        waited += 2


def main():
    wait_for_file(CONFIG_PATH)
    wait_for_file(DB_CONFIG_PATH)

    config = parse_kv_file(CONFIG_PATH)
    db_config = parse_kv_file(DB_CONFIG_PATH)

    sys.stdout.write(f"Loaded static config. feature_flag={config.get('FEATURE_FLAG')}\n")
    sys.stdout.write(f"Loaded dynamic DB credentials for user={db_config.get('POSTGRES_USER')}\n")
    sys.stdout.flush()

    while True:
        config = parse_kv_file(CONFIG_PATH)
        db_config = parse_kv_file(DB_CONFIG_PATH)
        sys.stdout.write(
            f"heartbeat api_key_present={bool(config.get('API_KEY'))} "
            f"db_user={db_config.get('POSTGRES_USER')}\n"
        )
        sys.stdout.flush()
        time.sleep(30)


if __name__ == "__main__":
    main()
