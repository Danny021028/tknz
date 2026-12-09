# FPGA Tokenizer for Llama 3.2

A SystemVerilog tokenizer for Llama 3.2. The current version is **v0.7.2**. It splits the input byte stream, recognizes special tokens, and applies byte-pair encoding (BPE) using a precomputed merge table stored in a single ROM.

| Directory | Contents |
| --- | --- |
| [tknz/sv](tknz/sv/) | Tokenizer RTL and SystemVerilog testbench |
| [tknz/python](tknz/python/) | Vocabulary generator and tokenizer data |
| [tknz/sim](tknz/sim/) | Vocabulary ROM image and ModelSim launch scripts |
| [tknz/syn](tknz/syn/) | Synplify launch script |
| [tknz/history](tknz/history/) | Earlier snapshots and version history |

## Generate or verify the vocabulary ROM

Run from the repository root.

```sh
python3 tknz/python/build_vocab_mem.py
python3 tknz/python/build_vocab_mem.py --check
```

The repository includes the generated `tknz/sim/vocab.mem`. The ModelSim and Synplify launchers source the lab tool environments. Run them from their respective directories.

See the [tokenizer README](tknz/README.md) for the ROM layout and [version history](VERSION_HISTORY.md) for the architecture changes.
