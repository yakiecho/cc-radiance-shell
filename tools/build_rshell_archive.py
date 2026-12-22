from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE_FILES = ("init.lua", "rshell.lua", "archive/tinyarc.lua", "core/file_io.lua", "core/output_capture.lua", "core/history.lua", "core/executor.lua", "core/expansion.lua", "core/parser.lua", "core/links.lua", "core/line_editor.lua", "core/completion.lua", "core/storage.lua", "core/file_utils.lua", "core/arithmetic.lua", "core/path_commands.lua", "core/stream_commands.lua", "core/storage_commands.lua", "core/file_commands.lua", "tests/selftest.lua")
OUTPUT_FILE = ROOT / "rshell.ta"
MAX_DISTANCE = 4095
MAX_MATCH = 18
WINDOW_SIZE = 4096


def lua_quote(data):
    result = bytearray(b'"')
    for value in data:
        if value == 34:
            result.extend(b'\\"')
        elif value == 92:
            result.extend(b'\\\\')
        elif value == 10:
            result.extend(b'\\n')
        elif value == 13:
            result.extend(b'\\r')
        elif value == 9:
            result.extend(b'\\t')
        elif value == 8:
            result.extend(b'\\b')
        elif value == 12:
            result.extend(b'\\f')
        elif value < 32 or value == 127:
            result.extend(f"\\{value:03d}".encode("ascii"))
        else:
            result.append(value)
    result.append(34)
    return bytes(result)


def serialize_runtime_tree():
    directory = ROOT / "radiance-shell"
    values = {}
    for name in SOURCE_FILES:
        path = directory / name
        if not path.is_file():
            raise FileNotFoundError(f"Required runtime file is missing: {path}")
        values[name] = path.read_bytes()

    entries = [
        b"[" + lua_quote(name.encode("utf-8")) + b"]=" + lua_quote(values[name])
        for name in SOURCE_FILES
    ]
    return b"{" + b",".join(entries) + b"}"


def compress(data):
    output = bytearray()
    index = 0
    size = len(data)

    while index < size:
        best_length = 0
        best_distance = 0
        max_distance = min(index, MAX_DISTANCE)
        max_length = min(size - index, MAX_MATCH)

        if max_length >= 3 and max_distance > 0:
            target = data[index:index + 3]
            position = data.find(target, index - max_distance, index)

            while position >= 0 and position < index:
                length = 3
                while (
                    length < max_length
                    and data[position + length] == data[index + length]
                ):
                    length += 1

                if length > best_length:
                    best_length = length
                    best_distance = index - position
                    if best_length == max_length:
                        break

                position = data.find(target, position + 1, index)

        if best_length >= 3:
            code = (best_distance << 4) | (best_length - 3)
            output.extend((0, (code >> 8) & 0xFF, code & 0xFF))
            index += best_length
        else:
            value = data[index]
            if value == 0:
                output.extend((0, 0, 0))
            else:
                output.append(value)
            index += 1

    return bytes(output)


def decompress(data):
    output = bytearray()
    index = 0

    while index < len(data):
        value = data[index]
        if value != 0:
            output.append(value)
            index += 1
            continue

        if index + 2 >= len(data):
            raise ValueError("Compressed archive ends with an incomplete marker.")

        code = (data[index + 1] << 8) | data[index + 2]
        index += 3

        if code == 0:
            output.append(0)
        else:
            distance = code >> 4
            length = (code & 0x0F) + 3
            if distance < 1 or distance > MAX_DISTANCE or distance > len(output):
                raise ValueError("Compressed archive contains an invalid back-reference.")

            for _ in range(length):
                output.append(output[-distance])
                if len(output) > 2 * 1024 * 1024:
                    raise ValueError("Expanded archive exceeds the 2 MiB limit.")

        if len(output) > 2 * 1024 * 1024:
            raise ValueError("Expanded archive exceeds the 2 MiB limit.")

    return bytes(output)


def main():
    raw = serialize_runtime_tree()
    archive = compress(raw)
    if decompress(archive) != raw:
        raise RuntimeError("TinyArc round-trip validation failed.")

    OUTPUT_FILE.write_bytes(archive)
    print(f"Included: {', '.join(SOURCE_FILES)}")
    print(f"Uncompressed: {len(raw):,} bytes")
    print(f"Compressed: {len(archive):,} bytes")
    print(f"Compression ratio: {len(archive) / max(1, len(raw)):.1%}")
    print(f"Written: {OUTPUT_FILE}")


if __name__ == "__main__":
    main()
