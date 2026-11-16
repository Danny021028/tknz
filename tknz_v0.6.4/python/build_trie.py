"""Generate or verify the seven ROM images required by tknz_v0.6.4."""

import argparse
import hashlib
from io import BytesIO
from pathlib import Path
import re
import struct
from tempfile import TemporaryDirectory

PROJECT_DIR = Path(__file__).resolve().parent.parent
VOCAB_SIZE = 128256
PAIR_ENTRIES = 280147
PAIR_BUCKET_BITS = 19
PAIR_PTR_BITS = 19
INVALID_PAIR_PTR = (1 << PAIR_PTR_BITS) - 1
PAIR_BUCKETS = 1 << PAIR_BUCKET_BITS
INVALID_SCORE_RANK = (1 << 17) - 1

# The RTL has fixed depths. Reject incompatible vocabularies before writing.
ROM_LAYOUT = {
    "pair_meta.mem": (32, 2, "lookup_roms", "pair_meta"),
    "pair_bucket_head_bank0.mem": (PAIR_PTR_BITS, PAIR_BUCKETS // 2, "lookup_roms_bucket_bank", "mem"),
    "pair_bucket_head_bank1.mem": (PAIR_PTR_BITS, PAIR_BUCKETS // 2, "lookup_roms_bucket_bank", "mem"),
    "pair_next.mem": (PAIR_PTR_BITS, PAIR_ENTRIES, "lookup_roms_next", "mem"),
    "pair_left_id.mem": (32, PAIR_ENTRIES, "lookup_roms_left_id", "mem"),
    "pair_right_id.mem": (32, PAIR_ENTRIES, "lookup_roms_right_id", "mem"),
    "pair_merged_id.mem": (32, PAIR_ENTRIES, "lookup_roms_merged_id", "mem"),
}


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
    rtl = (PROJECT_DIR / "sv/lookup_roms.sv").read_text()
    for name, (width, depth, module, array) in ROM_LAYOUT.items():
        block = re.search(rf"(?ms)^module {module}\b(.*?)^endmodule", rtl)
        declaration = re.search(rf"reg\s*\[(\d+):0\]\s*{array}\s*\[0:(\d+)\]",
                                block[1]) if block else None
        shape = tuple(int(n) + 1 for n in declaration.groups()) if declaration else None
        if shape != (width, depth) or f'"{name}"' not in rtl:
            raise ValueError(f"{name}: expected {depth} words of {width} bits in {module}")



def build_pair_merges(tokens):
    token_by_bytes = {tok_bytes: (token_id, score_bits)
                      for token_id, score_bits, score, tok_bytes in tokens}
    pair_best = {}

    for merged_id, score_bits, score, tok_bytes in tokens:
        for split in range(1, len(tok_bytes)):
            left = token_by_bytes.get(tok_bytes[:split])
            right = token_by_bytes.get(tok_bytes[split:])
            if left is None or right is None:
                continue

            key = (left[0], right[0])
            old = pair_best.get(key)
            if old is None or score_bits < old[1]:
                pair_best[key] = (merged_id, score_bits)

    return pair_best


def pair_hash(left_id, right_id):
    mixed = ((left_id * 0x1F123BB5) ^ (right_id * 0x5BD1E995)) & 0xFFFFFFFF
    return mixed & (PAIR_BUCKETS - 1)


def build_pair_hash(pair_best):
    if len(pair_best) > INVALID_PAIR_PTR:
        raise ValueError(f"{len(pair_best)} pairs exceed the 19-bit pointer format")
    bucket_head = [INVALID_PAIR_PTR] * PAIR_BUCKETS
    entries = []

    for left_id, right_id in sorted(pair_best.keys()):
        merged_id, score_bits = pair_best[(left_id, right_id)]
        score = struct.unpack("<f", struct.pack("<I", score_bits))[0]
        if not 0 <= merged_id < INVALID_SCORE_RANK or score != merged_id:
            raise ValueError(
                f"pair ({left_id}, {right_id}) has score {score} and merged ID "
                f"{merged_id}; expected equal values below {INVALID_SCORE_RANK}"
            )
        bucket = pair_hash(left_id, right_id)
        next_idx = bucket_head[bucket]
        entry_idx = len(entries)
        entries.append((next_idx, left_id, right_id, merged_id))
        bucket_head[bucket] = entry_idx

    pair_next = [entry[0] for entry in entries]
    pair_left_id = [entry[1] for entry in entries]
    pair_right_id = [entry[2] for entry in entries]
    pair_merged_id = [entry[3] for entry in entries]

    return bucket_head, pair_next, pair_left_id, pair_right_id, pair_merged_id


def encode_mem(name, values):
    width, depth, _, _ = ROM_LAYOUT[name]
    if len(values) != depth:
        raise ValueError(f"{name}: got {len(values)} words, expected {depth}")
    limit = 1 << width
    for index, value in enumerate(values):
        if not 0 <= value < limit:
            raise ValueError(f"{name}[{index}]: {value:#x} does not fit {width} bits")
        if width == PAIR_PTR_BITS and value != INVALID_PAIR_PTR and value >= PAIR_ENTRIES:
            raise ValueError(f"{name}[{index}]: pointer {value} is outside the entry ROM")
    digits = (width + 3) // 4
    return "".join(f"{value:0{digits}x}\n" for value in values)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tokenizer", type=Path, default=PROJECT_DIR / "python/tokenizer.bin",
                        help="input tokenizer.bin (default: the project copy)")
    parser.add_argument("--out-dir", type=Path, default=PROJECT_DIR / "sim",
                        help="ROM directory (default: the project sim directory)")
    parser.add_argument("--check", action="store_true",
                        help="verify all existing ROM images against the tokenizer without writing")
    args = parser.parse_args()

    try:
        validate_rom_layout()
        tokenizer_data = args.tokenizer.read_bytes()
        tokens = read_tokenizer(tokenizer_data)
        validate_tokenizer(tokens)
        pair_best = build_pair_merges(tokens)
        if len(pair_best) != PAIR_ENTRIES:
            raise ValueError(f"got {len(pair_best)} pairs, RTL requires {PAIR_ENTRIES}")
        bucket, next_ptr, left_id, right_id, merged_id = build_pair_hash(pair_best)
        half = PAIR_BUCKETS // 2
        tables = {
            "pair_meta.mem": [PAIR_BUCKETS, len(pair_best)],
            "pair_bucket_head_bank0.mem": bucket[:half],
            "pair_bucket_head_bank1.mem": bucket[half:],
            "pair_next.mem": next_ptr,
            "pair_left_id.mem": left_id,
            "pair_right_id.mem": right_id,
            "pair_merged_id.mem": merged_id,
        }
        images = {name: encode_mem(name, values) for name, values in tables.items()}

        if args.check:
            for name, image in images.items():
                path = args.out_dir / name
                if path.read_text(encoding="ascii") != image:
                    raise ValueError(f"{path}: does not match the ROM generated from {args.tokenizer}")
        else:
            args.out_dir.mkdir(parents=True, exist_ok=True)
            # Stage all images before installing them. Replace each file atomically.
            with TemporaryDirectory(prefix=".rom-", dir=args.out_dir) as tmp:
                for name, image in images.items():
                    (Path(tmp) / name).write_bytes(image.encode("ascii"))
                for name in images:
                    (Path(tmp) / name).replace(args.out_dir / name)
    except (OSError, ValueError, RuntimeError) as exc:
        parser.exit(1, f"error: {exc}\n")

    digest = hashlib.sha256(tokenizer_data).hexdigest()
    print(f"{'Verified' if args.check else 'Generated'} {len(images)} ROM images in {args.out_dir}")
    print(f"{len(tokens)} tokens, {len(pair_best)} pairs, tokenizer SHA-256 {digest}")


if __name__ == "__main__":
    main()
