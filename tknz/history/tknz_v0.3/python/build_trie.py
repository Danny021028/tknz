import os
import struct

TOKENIZER_PATH = "tokenizer.bin"
OUT_DIR = "."
MAX_TOKENS = 128255
INVALID_U32 = 0xFFFFFFFF
PAIR_BUCKET_BITS = 19
PAIR_BUCKETS = 1 << PAIR_BUCKET_BITS


def read_tokenizer(path, max_tokens=None):
    tokens = []
    with open(path, "rb") as f:
        header = f.read(4)
        if len(header) != 4:
            raise RuntimeError("failed to read max_token_length")

        max_token_length = struct.unpack("<I", header)[0]
        print(f"max_token_length = {max_token_length}")

        token_id = 0
        while True:
            if max_tokens is not None and token_id > max_tokens:
                break

            score_bytes = f.read(4)
            if len(score_bytes) == 0:
                break
            if len(score_bytes) != 4:
                raise RuntimeError(f"incomplete score at token {token_id}")

            len_bytes = f.read(4)
            if len(len_bytes) != 4:
                raise RuntimeError(f"incomplete len at token {token_id}")

            tok_len = struct.unpack("<I", len_bytes)[0]
            tok = f.read(tok_len)
            if len(tok) != tok_len:
                raise RuntimeError(f"incomplete token bytes at token {token_id}")

            score_bits = struct.unpack("<I", score_bytes)[0]
            score = struct.unpack("<f", score_bytes)[0]
            tokens.append((token_id, score_bits, score, tok))
            token_id += 1

    return tokens


def build_byte_lookup(tokens):
    byte_token_id = [INVALID_U32] * 256
    byte_score_bits = [INVALID_U32] * 256

    for token_id, score_bits, score, tok_bytes in tokens:
        if len(tok_bytes) != 1:
            continue

        b = tok_bytes[0]
        if byte_token_id[b] == INVALID_U32 or score_bits < byte_score_bits[b]:
            byte_token_id[b] = token_id
            byte_score_bits[b] = score_bits

    return byte_token_id, byte_score_bits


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
    bucket_head = [INVALID_U32] * PAIR_BUCKETS
    entries = []

    for left_id, right_id in sorted(pair_best.keys()):
        merged_id, score_bits = pair_best[(left_id, right_id)]
        bucket = pair_hash(left_id, right_id)
        next_idx = bucket_head[bucket]
        entry_idx = len(entries)
        entries.append((next_idx, left_id, right_id, merged_id, score_bits))
        bucket_head[bucket] = entry_idx

    pair_next = [entry[0] for entry in entries]
    pair_left_id = [entry[1] for entry in entries]
    pair_right_id = [entry[2] for entry in entries]
    pair_merged_id = [entry[3] for entry in entries]
    pair_score_bits = [entry[4] for entry in entries]
    pair_score_rank = [int(struct.unpack("<f", struct.pack("<I", bits))[0])
                       for bits in pair_score_bits]

    return bucket_head, pair_next, pair_left_id, pair_right_id, pair_merged_id, pair_score_bits, pair_score_rank


def write_mem(path, values, width_hex):
    with open(path, "w", encoding="utf-8") as f:
        for value in values:
            f.write(f"{value:0{width_hex}x}\n")


def main():
    os.makedirs(OUT_DIR, exist_ok=True)

    tokens = read_tokenizer(TOKENIZER_PATH, MAX_TOKENS)
    print(f"read {len(tokens)} tokens")

    byte_token_id, byte_score_bits = build_byte_lookup(tokens)
    write_mem(os.path.join(OUT_DIR, "byte_token_id.mem"), byte_token_id, 8)
    write_mem(os.path.join(OUT_DIR, "byte_score_bits.mem"), byte_score_bits, 8)

    pair_best = build_pair_merges(tokens)
    print(f"pairs = {len(pair_best)}")

    bucket_head, pair_next, pair_left_id, pair_right_id, pair_merged_id, pair_score_bits, pair_score_rank = \
        build_pair_hash(pair_best)

    write_mem(os.path.join(OUT_DIR, "pair_meta.mem"), [PAIR_BUCKETS, len(pair_best)], 8)
    write_mem(os.path.join(OUT_DIR, "pair_bucket_head.mem"), bucket_head, 8)
    write_mem(os.path.join(OUT_DIR, "pair_next.mem"), pair_next, 8)
    write_mem(os.path.join(OUT_DIR, "pair_left_id.mem"), pair_left_id, 8)
    write_mem(os.path.join(OUT_DIR, "pair_right_id.mem"), pair_right_id, 8)
    write_mem(os.path.join(OUT_DIR, "pair_merged_id.mem"), pair_merged_id, 8)
    write_mem(os.path.join(OUT_DIR, "pair_score_bits.mem"), pair_score_bits, 8)
    write_mem(os.path.join(OUT_DIR, "pair_score_rank.mem"), pair_score_rank, 5)

    print("wrote byte and pair mem files")


if __name__ == "__main__":
    main()
