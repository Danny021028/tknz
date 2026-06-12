import argparse
import math
import os
import shutil
import struct

ROOT = "/Users/depengkong/Projects/codex/llm on fpga"
MODEL_DIR = os.path.join(ROOT, "llama3.2.c")
OUT_DIR = os.path.join(ROOT, "ebd", "python")
SIM_DIR = os.path.join(ROOT, "ebd", "sim")
MODEL_PATH = os.path.join(MODEL_DIR, "Llama-3.2-1B-Instruct.bin")

Q_MAX = 127


def f32_to_bits(value):
    return struct.unpack("<I", struct.pack("<f", value))[0]


def clamp_i8(value):
    return max(-127, min(127, int(round(value))))


def write_mem(path, values, width_hex):
    with open(path, "w", encoding="utf-8") as f:
        for value in values:
            f.write(f"{value:0{width_hex}x}\n")


def read_model_header(path):
    with open(path, "rb") as f:
        header = f.read(28)
        if len(header) != 28:
            raise RuntimeError("failed to read model header")
    return struct.unpack("<7i", header)


def write_chunked_mem(prefix, rows, rows_per_file, width_hex):
    file_idx = 0
    for start in range(0, len(rows), rows_per_file):
        chunk = rows[start:start + rows_per_file]
        flat = []
        for row in chunk:
            flat.extend(row)
        path = os.path.join(OUT_DIR, f"{prefix}_{file_idx}.mem")
        write_mem(path, flat, width_hex)
        file_idx += 1


def quantize_row(norm_row, group_size):
    q_values = []
    scale_bits = []

    for group_start in range(0, len(norm_row), group_size):
        group = norm_row[group_start:group_start + group_size]
        max_abs = max(abs(v) for v in group)
        scale = max_abs / Q_MAX if max_abs != 0.0 else 1.0
        scale_bits.append(f32_to_bits(scale))

        for value in group:
            q = clamp_i8(value / scale) if scale != 0.0 else 0
            q_values.append(q & 0xFF)

    return q_values, scale_bits


def export_embedding_tables(model_path, dim, vocab_size, max_tokens, rows_per_file, group_size):
    tokens_to_export = vocab_size if max_tokens <= 0 else min(vocab_size, max_tokens)
    if dim % group_size != 0:
        raise RuntimeError(f"dim={dim} must be divisible by group_size={group_size}")

    scales_per_token = dim // group_size
    q_rows = []
    scale_rows = []

    with open(model_path, "rb") as f:
        f.seek(28)
        for token_id in range(vocab_size):
            raw = f.read(dim * 4)
            if len(raw) != dim * 4:
                raise RuntimeError(f"incomplete embedding row at token {token_id}")
            if token_id >= tokens_to_export:
                continue

            row = list(struct.unpack(f"<{dim}f", raw))
            norm_sq = 0.0
            for value in row:
                norm_sq += value * value

            norm = math.sqrt(norm_sq)
            if norm == 0.0:
                norm = 1.0

            norm_row = [value / norm for value in row]
            q_values, scale_bits = quantize_row(norm_row, group_size)
            q_rows.append(q_values)
            scale_rows.append(scale_bits)

    write_mem(
        os.path.join(OUT_DIR, "embedding_meta.mem"),
        [vocab_size, dim, tokens_to_export, rows_per_file, group_size, scales_per_token],
        8,
    )
    write_chunked_mem("embedding_q8", q_rows, rows_per_file, 2)
    write_chunked_mem("embedding_scale", scale_rows, rows_per_file, 8)


def remove_old_outputs():
    for base_dir in (OUT_DIR, SIM_DIR):
        if not os.path.isdir(base_dir):
            continue
        for name in os.listdir(base_dir):
            if name.startswith("embedding_") and name.endswith(".mem"):
                os.remove(os.path.join(base_dir, name))


def copy_mem_to_sim():
    for name in os.listdir(OUT_DIR):
        if name.endswith(".mem"):
            shutil.copy2(os.path.join(OUT_DIR, name), os.path.join(SIM_DIR, name))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--max-tokens", type=int, default=0,
                        help="0 means export all tokens")
    parser.add_argument("--rows-per-file", type=int, default=1024,
                        help="number of token rows per chunk file")
    parser.add_argument("--group-size", type=int, default=64,
                        help="quantization group size")
    args = parser.parse_args()

    os.makedirs(OUT_DIR, exist_ok=True)
    os.makedirs(SIM_DIR, exist_ok=True)
    remove_old_outputs()

    dim, hidden_dim, n_layers, n_heads, n_kv_heads, vocab_size_raw, seq_len = read_model_header(MODEL_PATH)
    vocab_size = abs(vocab_size_raw)

    export_embedding_tables(
        MODEL_PATH,
        dim,
        vocab_size,
        max_tokens=args.max_tokens,
        rows_per_file=args.rows_per_file,
        group_size=args.group_size,
    )
    copy_mem_to_sim()

    exported_rows = vocab_size if args.max_tokens <= 0 else min(vocab_size, args.max_tokens)
    print(f"vocab_size       = {vocab_size}")
    print(f"dim              = {dim}")
    print(f"exported_rows    = {exported_rows}")
    print(f"rows_per_file    = {args.rows_per_file}")
    print(f"group_size       = {args.group_size}")
    print("wrote quantized embedding tables to ebd/python and copied .mem files to ebd/sim")


if __name__ == "__main__":
    main()
