"""Generate vocab.mem, the packed ROM of row offsets and precomputed BPE pairs."""
import argparse
import hashlib
from io import BytesIO
from pathlib import Path
import re
import struct
from tempfile import TemporaryDirectory

PROJECT_DIR = Path(__file__).resolve().parent.parent
VOCAB_SIZE = 128256
PAIR_COUNT = 280147
ENTRY_BASE = (VOCAB_SIZE + 1 + 2) // 3
ROM_WORDS = ENTRY_BASE + (PAIR_COUNT + 1) // 2
WORD_BITS = 68

def read_tokenizer(data):
    tokens = []
    with BytesIO(data) as f:
        header = f.read(4)
        if len(header) != 4:
            raise RuntimeError("failed to read max_token_length")

        max_token_length = struct.unpack("<I", header)[0]
        if max_token_length == 0:
            raise ValueError("tokenizer maximum token length is zero")

        for token_id in range(VOCAB_SIZE):
            score_bytes = f.read(4)
            if len(score_bytes) != 4:
                raise RuntimeError(f"incomplete score at token {token_id}")

            len_bytes = f.read(4)
            if len(len_bytes) != 4:
                raise RuntimeError(f"incomplete len at token {token_id}")

            tok_len = struct.unpack("<I", len_bytes)[0]
            if not 0 < tok_len <= max_token_length:
                raise ValueError(f"invalid byte length {tok_len} at token {token_id}")
            tok = f.read(tok_len)
            if len(tok) != tok_len:
                raise RuntimeError(f"incomplete token bytes at token {token_id}")

            score_bits = struct.unpack("<I", score_bytes)[0]
            score = struct.unpack("<f", score_bytes)[0]
            tokens.append((token_id, score_bits, score, tok))

        if f.read(1):
            raise ValueError(f"unexpected data after {VOCAB_SIZE} tokenizer entries")

    return tokens


def validate_tokenizer(tokens):
    token_ids = {token: token_id for token_id, _, _, token in tokens}
    if len(token_ids) != VOCAB_SIZE:
        raise ValueError("tokenizer contains duplicate token byte strings")

    rtl = (PROJECT_DIR / "sv/byte_token.sv").read_text()
    literal = re.search(r"BYTE_TOKEN_ID\s*\[0:255\]\s*=\s*'\{([^}]+)\}", rtl)
    rtl_ids = [int(v, 16) for v in re.findall(r"8'h([0-9a-f]+)", literal[1], re.I)] if literal else []
    if [token_ids.get(bytes([b])) for b in range(256)] != rtl_ids:
        raise ValueError("tokenizer single-byte IDs differ from byte_token.sv")

    # These 256 IDs are emitted directly by special_stream.sv.
    special = [b"<|begin_of_text|>", b"<|end_of_text|>", b"<|start_header_id|>",
               b"<|end_header_id|>", b"<|eot_id|>"]
    reserved = [f"<|reserved_special_token_{n}|>".encode("ascii") for n in range(251)]
    expected = special[:2] + reserved[:4] + special[2:4] + reserved[4:5] + special[4:] + reserved[5:]
    for token_id, token in enumerate(expected, start=128000):
        if tokens[token_id][3] != token:
            raise ValueError(f"tokenizer special token {token_id} must be {token!r}")




def validate_rom_layout():
    controller = (PROJECT_DIR / "sv/lookup_token.sv").read_text()
    constants = {"VOCAB_SIZE": VOCAB_SIZE, "PAIR_COUNT": PAIR_COUNT,
                 "ENTRY_BASE": ENTRY_BASE, "ROM_WORDS": ROM_WORDS}
    for name, expected in constants.items():
        match = re.search(rf"localparam integer {name}\s*=\s*(\d+)", controller)
        if not match or int(match[1]) != expected:
            raise ValueError(f"RTL {name} differs from the fixed ROM layout")
    widths = {"TOKEN_ID_W": 17, "OFFSET_W": 19, "OFFSETS_PER_WORD": 3}
    for name, expected in widths.items():
        match = re.search(rf"localparam integer {name}\s*=\s*(\d+)\s*;", controller)
        if not match or int(match[1]) != expected:
            raise ValueError(f"RTL {name} differs from the fixed ROM layout")
    if not (
        re.search(r"localparam integer ENTRY_W\s*=\s*2 \* TOKEN_ID_W\s*;", controller)
        and re.search(r"localparam integer ROM_W\s*=\s*2 \* ENTRY_W\s*;", controller)
        and 'reg [ROM_W-1:0] mem [0:ROM_WORDS-1]' in controller
    ):
        raise ValueError("ROM width/depth mismatch")


def build_image(tokens):
    by_bytes = {data: token_id for token_id, _, _, data in tokens}
    rows = [[] for _ in tokens]
    for merged, _, score, data in tokens:
        if score != merged:
            raise ValueError(f"score differs from original ID at {merged}")
        for split in range(1, len(data)):
            left = by_bytes.get(data[:split])
            right = by_bytes.get(data[split:])
            if left is not None and right is not None:
                rows[left].append((right, merged))

    words = [0] * ROM_WORDS
    position = 0
    for left, row in enumerate(rows):
        words[left // 3] |= position << (19 * (left % 3))
        for right, merged in sorted(row):
            if position >= PAIR_COUNT:
                raise ValueError("pair count exceeds fixed RTL layout")
            record = (right << 17) | merged
            words[ENTRY_BASE + position // 2] |= record << (34 * (position % 2))
            position += 1
    if position != PAIR_COUNT:
        raise ValueError(f"expected {PAIR_COUNT} pairs, found {position}")
    words[VOCAB_SIZE // 3] |= position << (19 * (VOCAB_SIZE % 3))
    return words


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tokenizer", type=Path, default=PROJECT_DIR / "python/tokenizer.bin")
    parser.add_argument("--out-dir", type=Path, default=PROJECT_DIR / "sim")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    try:
        validate_rom_layout()
        raw = args.tokenizer.read_bytes()
        tokens = read_tokenizer(raw)
        validate_tokenizer(tokens)
        words = build_image(tokens)
        image = "".join(f"{word:017x}\n" for word in words).encode("ascii")
        target = args.out_dir / "vocab.mem"
        if args.check:
            if target.read_bytes() != image:
                raise ValueError(f"{target}: differs from generated image")
        else:
            args.out_dir.mkdir(parents=True, exist_ok=True)
            with TemporaryDirectory(prefix=".vocab-", dir=args.out_dir) as temp:
                staged = Path(temp) / "vocab.mem"
                staged.write_bytes(image)
                staged.replace(target)
    except (OSError, ValueError, RuntimeError) as exc:
        parser.exit(1, f"error: {exc}\n")
    print(f"{'Verified' if args.check else 'Generated'} {target}")
    print(f"{len(tokens)} tokens, {PAIR_COUNT} precomputed pairs")
    print(f"{ROM_WORDS} x 68 bits = {ROM_WORDS * WORD_BITS} bits ({ROM_WORDS * WORD_BITS / 8 / 1048576:.6f} MiB)")
    print(f"tokenizer SHA-256 {hashlib.sha256(raw).hexdigest()}")


if __name__ == "__main__":
    main()
