# Llama 3.2 on FPGA

This project explores how to move parts of a Llama 3.2 inference pipeline from a CPU-style C implementation toward FPGA-friendly RTL. The repository contains three main parts:

- `llama3.2.c/`: a C reference implementation for Llama 3.2 inference.
- `tknz/`: a SystemVerilog tokenizer core that implements the byte-token and BPE merge flow.
- `ebd/`: an extended SystemVerilog prototype that connects the tokenizer output to quantized embedding lookup and adjacent-token similarity calculation.

The current software model file is Llama 3.2 1B Instruct, but the tokenizer logic is shared by Llama 3.2 1B and 3B. When switching from 1B to 3B, the model weights and embedding tables need to be regenerated; the tokenizer tables can remain the same as long as the tokenizer vocabulary is unchanged.

## Project Layout

```text
.
├── llama3.2.c/
│   ├── run.c
│   ├── runq.c
│   ├── export.py
│   ├── tokenizer.bin
│   ├── tokenizer.model
│   └── Llama-3.2-1B-Instruct.bin
├── tknz/
│   ├── python/
│   │   ├── tokenizer.bin
│   │   └── build_trie.py
│   ├── sv/
│   │   ├── tknz_top.sv
│   │   ├── byte_token.sv
│   │   ├── select_token.sv
│   │   ├── lookup_token.sv
│   │   ├── score_select_tree.sv
│   │   ├── stream_fifo.sv
│   │   └── tknz_tb.sv
│   ├── sim/
│   │   ├── *.mem
│   │   ├── tknz_sim.do
│   │   └── run_sim
│   └── syn/
│       └── run_syn
└── ebd/
    ├── python/
    │   └── export_embedding_tables.py
    ├── sv/
    │   ├── ebd_top.sv
    │   ├── ebd.sv
    │   ├── ebd_tb.sv
    │   └── tokenizer RTL modules
    └── sim/
        ├── embedding_q8_*.mem
        ├── embedding_scale_*.mem
        ├── embedding_meta.mem
        ├── ebd_sim.do
        └── run_ebd
```

## Reference C Inference

The `llama3.2.c/` folder is the software reference. It can run Llama 3.2 checkpoints in C.

Important files:

- `run.c`: fp32 inference path.
- `runq.c`: int8 quantized inference path.
- `export.py`: converts Hugging Face Llama models into the `.bin` format used by `run.c`.
- `tokenizer.bin`: serialized tokenizer vocabulary.
- `Llama-3.2-1B-Instruct.bin`: current 1B Instruct model checkpoint.

Build and run:

```bash
cd llama3.2.c
make run
./run Llama-3.2-1B-Instruct.bin -m chat
```

To export a 3B Instruct checkpoint:

```bash
python3 export.py Llama-3.2-3B-Instruct.bin --hf meta-llama/Llama-3.2-3B-Instruct
./run Llama-3.2-3B-Instruct.bin -m chat
```

The C inference code reads model dimensions from the `.bin` header, so `run.c` does not need hard-coded changes when switching between 1B and 3B.

## Tokenizer RTL (`tknz`)

The `tknz/` folder implements the tokenizer core in SystemVerilog. Its goal is not to translate the C tokenizer line by line, but to reorganize the BPE merge algorithm into hardware-friendly streaming and parallel structures.

Top-level data flow:

```text
input byte stream
    ↓
byte_token
    ↓
stream_fifo
    ↓
select_token
    ↓
output token_id + token_len
```

Supporting modules:

- `byte_token.sv`: converts input bytes into initial byte-level token ids.
- `lookup_token.sv`: checks whether a pair of token ids can merge.
- `score_select_tree.sv`: finds the best pair to merge using a parallel comparison tree.
- `select_token.sv`: maintains the token sequence, performs BPE merge steps, and outputs final tokens.
- `stream_fifo.sv`: decouples the byte-token stage from the merge stage.
- `tknz_top.sv`: integrates the tokenizer pipeline.
- `tknz_tb.sv`: testbench for simulation.

### Why this is FPGA-friendly

The C tokenizer works in a CPU-style sequence:

```text
generate initial tokens
scan all adjacent pairs
select best pair
merge one pair
repair neighboring pairs
repeat until no pair can merge
```

The RTL version improves this structure in three ways:

1. **Streaming input**: bytes enter through a valid-ready interface.
2. **Pipeline separation**: byte tokenization and BPE merge are separated by a FIFO.
3. **Parallel selection**: `score_select_tree` replaces repeated CPU-style linear scans with a hardware comparison tree.

### Tokenizer table generation

`tknz/python/build_trie.py` reads `tokenizer.bin` and produces `.mem` files used by the RTL:

- `byte_token_id.mem`
- `byte_score_bits.mem`
- `pair_bucket_head.mem`
- `pair_next.mem`
- `pair_left_id.mem`
- `pair_right_id.mem`
- `pair_merged_id.mem`
- `pair_score_bits.mem`
- `pair_score_rank.mem`
- `pair_meta.mem`

The original `tokenizer.bin` is a variable-length CPU-friendly file. The Python preprocessing step converts it into fixed-width lookup tables that are more suitable for ROM/BRAM-based hardware lookup.

Run table generation:

```bash
cd tknz/python
python3 build_trie.py
```

The generated `.mem` files should be available in `tknz/sim/` for simulation.

Run tokenizer simulation:

```bash
cd tknz/sim
./run_sim
```

The testbench currently uses a fixed input string in `tknz/sv/tknz_tb.sv`.

## Embedding Prototype (`ebd`)

The `ebd/` folder extends the tokenizer pipeline by adding an embedding lookup and similarity calculation stage.

Top-level data flow:

```text
input byte stream
    ↓
tknz_top
    ↓
token_id stream
    ↓
embedding_similarity
    ↓
similarity between adjacent token embeddings
```

Important files:

- `ebd_top.sv`: wraps tokenizer output and embedding similarity output.
- `ebd.sv`: implements `embedding_similarity`.
- `ebd_tb.sv`: simulation testbench.
- `python/export_embedding_tables.py`: extracts and quantizes embedding rows from the model `.bin`.

The embedding stage records adjacent token pairs:

```text
(previous_token_id, current_token_id)
```

Then it loads the two corresponding quantized embedding rows, reconstructs values using scale factors, and computes their dot-product similarity.

### Embedding table format

`export_embedding_tables.py` reads the embedding matrix from the model checkpoint and exports:

- `embedding_q8_*.mem`: int8 quantized embedding values.
- `embedding_scale_*.mem`: fp32 scale values, stored as raw bits.
- `embedding_meta.mem`: metadata for the exported embedding table.

The current metadata is:

```text
vocab_size       = 128256
embedding_dim    = 2048
exported_tokens  = 128256
rows_per_file    = 1024
group_size       = 64
scales_per_token = 32
```

This means the current embedding export matches the 1B model, whose embedding dimension is 2048.

Run embedding table export:

```bash
cd ebd/python
python3 export_embedding_tables.py
```

Run embedding simulation:

```bash
cd ebd/sim
./run_ebd
```

The testbench currently uses the input string `king queen` in `ebd/sv/ebd_tb.sv`.

## Switching from 1B to 3B

The tokenizer part is shared across Llama 3.2 1B and 3B, so these files can usually stay unchanged:

- `tokenizer.bin`
- `tokenizer.model`
- `tknz/sv/*`
- tokenizer `.mem` files, if generated from the same Llama 3.2 tokenizer

The model weights must be changed:

```bash
cd llama3.2.c
python3 export.py Llama-3.2-3B-Instruct.bin --hf meta-llama/Llama-3.2-3B-Instruct
```

The `ebd` embedding tables must also be regenerated for 3B, because the embedding dimension and weights change. For 1B, the embedding dimension is currently 2048. A 3B model requires updating:

- `ebd/python/export_embedding_tables.py` input model path.
- `ebd/sv/ebd.sv` parameter `EMBED_DIM`.
- regenerated `embedding_q8_*.mem`.
- regenerated `embedding_scale_*.mem`.
- regenerated `embedding_meta.mem`.

## Notes on Synthesizability

The tokenizer RTL is closer to the target hardware structure, with valid-ready streaming, FIFO buffering, pair lookup, and score selection logic.

The `ebd` embedding similarity module is currently more of a simulation prototype. It uses SystemVerilog features such as `shortreal`, dynamic `$readmemh` file loading with formatted filenames, and task-based chunk loading. These are useful for functional validation, but a production FPGA version should map embedding chunks into fixed ROM/BRAM or external memory interfaces.

## Current Project Status

- C reference inference works for Llama 3.2 model checkpoints.
- Tokenizer RTL implements the core byte-token and BPE merge flow.
- Tokenizer tables are generated from `tokenizer.bin`.
- Embedding prototype can consume tokenizer output and calculate adjacent-token embedding similarity in simulation.
- 1B to 3B migration mainly requires replacing model weights and regenerating embedding tables; tokenizer logic remains shared.

---

# Llama 3.2 on FPGA 中文说明

本项目主要研究如何把 Llama 3.2 推理流程中的部分模块，从原来的 CPU/C 语言串行实现，改造成更适合 FPGA 的 RTL 结构。整个项目主要分为三部分：

- `llama3.2.c/`：Llama 3.2 的 C 语言参考推理程序。
- `tknz/`：SystemVerilog 实现的 tokenizer 核心模块，主要完成 byte token 和 BPE merge。
- `ebd/`：在 tokenizer 后面继续连接 embedding lookup 和相邻 token embedding 相似度计算的 RTL 原型。

当前软件参考模型使用的是 Llama 3.2 1B Instruct。Llama 3.2 的 1B 和 3B 使用相同 tokenizer，因此 tokenizer 相关 RTL 和 tokenizer 查表数据可以复用。若从 1B 切换到 3B，主要需要替换模型权重，并重新导出 embedding 表。

## 项目目录结构

```text
.
├── llama3.2.c/
│   ├── run.c
│   ├── runq.c
│   ├── export.py
│   ├── tokenizer.bin
│   ├── tokenizer.model
│   └── Llama-3.2-1B-Instruct.bin
├── tknz/
│   ├── python/
│   │   ├── tokenizer.bin
│   │   └── build_trie.py
│   ├── sv/
│   │   ├── tknz_top.sv
│   │   ├── byte_token.sv
│   │   ├── select_token.sv
│   │   ├── lookup_token.sv
│   │   ├── score_select_tree.sv
│   │   ├── stream_fifo.sv
│   │   └── tknz_tb.sv
│   ├── sim/
│   │   ├── *.mem
│   │   ├── tknz_sim.do
│   │   └── run_sim
│   └── syn/
│       └── run_syn
└── ebd/
    ├── python/
    │   └── export_embedding_tables.py
    ├── sv/
    │   ├── ebd_top.sv
    │   ├── ebd.sv
    │   ├── ebd_tb.sv
    │   └── tokenizer RTL modules
    └── sim/
        ├── embedding_q8_*.mem
        ├── embedding_scale_*.mem
        ├── embedding_meta.mem
        ├── ebd_sim.do
        └── run_ebd
```

## C 语言参考推理程序

`llama3.2.c/` 是软件参考部分，可以直接运行 Llama 3.2 模型。

主要文件如下：

- `run.c`：fp32 推理程序。
- `runq.c`：int8 量化推理程序。
- `export.py`：将 Hugging Face 模型导出为本项目 C 程序使用的 `.bin` 格式。
- `tokenizer.bin`：序列化后的 tokenizer 词表文件。
- `Llama-3.2-1B-Instruct.bin`：当前使用的 1B Instruct 模型权重。

编译和运行：

```bash
cd llama3.2.c
make run
./run Llama-3.2-1B-Instruct.bin -m chat
```

如果要切换到 3B Instruct，可以重新导出模型：

```bash
python3 export.py Llama-3.2-3B-Instruct.bin --hf meta-llama/Llama-3.2-3B-Instruct
./run Llama-3.2-3B-Instruct.bin -m chat
```

`run.c` 会从模型 `.bin` 文件头部自动读取模型参数，例如 `dim`、`hidden_dim`、`n_layers`、`n_heads` 等。因此从 1B 换成 3B 时，C 推理代码本身不需要手动修改这些结构参数。

## Tokenizer RTL 模块 (`tknz`)

`tknz/` 文件夹实现了 tokenizer 的核心 RTL 逻辑。它不是简单把 C 代码逐行翻译成 Verilog，而是根据 FPGA 的特点，把原来 CPU 中串行执行的 BPE merge 流程重新组织成流式、流水线和并行查找结构。

顶层数据流如下：

```text
输入 byte stream
    ↓
byte_token
    ↓
stream_fifo
    ↓
select_token
    ↓
输出 token_id + token_len
```

主要模块说明：

- `byte_token.sv`：把输入 byte 转换为初始 byte-level token id。
- `lookup_token.sv`：查询两个相邻 token 是否可以合并。
- `score_select_tree.sv`：通过并行比较树选出当前最优先合并的 pair。
- `select_token.sv`：维护 token 链表，执行 BPE merge，并输出最终 token。
- `stream_fifo.sv`：连接前端 byte token 阶段和后端 merge 阶段。
- `tknz_top.sv`：tokenizer 顶层模块。
- `tknz_tb.sv`：tokenizer 仿真 testbench。

### 硬件化优化思路

原来的 C tokenizer 更接近 CPU 式串行流程：

```text
生成初始 token
扫描所有相邻 pair
找到最优 pair
合并一次
更新相邻 pair
重复直到不能继续合并
```

RTL 版本主要做了三点优化：

1. **流式输入**：输入 byte 通过 valid-ready 接口逐字节进入硬件。
2. **流水线拆分**：byte token 生成和 BPE merge 之间通过 FIFO 解耦。
3. **并行选择**：使用 `score_select_tree` 并行比较 pair score，替代 CPU 中反复线性扫描。

因此，这部分设计的重点不是照搬软件流程，而是把 tokenizer 的核心 BPE merge 逻辑改造成更适合 FPGA 的结构。

### tokenizer 查表数据生成

`tknz/python/build_trie.py` 读取 `tokenizer.bin`，并生成 RTL 使用的 `.mem` 查表文件：

- `byte_token_id.mem`
- `byte_score_bits.mem`
- `pair_bucket_head.mem`
- `pair_next.mem`
- `pair_left_id.mem`
- `pair_right_id.mem`
- `pair_merged_id.mem`
- `pair_score_bits.mem`
- `pair_score_rank.mem`
- `pair_meta.mem`

`tokenizer.bin` 本身是适合 CPU 顺序读取的变长文件。Python 脚本会提前把它拆解成固定宽度的查表数据，方便 FPGA 中用 ROM/BRAM 或仿真内存读取。

生成 tokenizer 表：

```bash
cd tknz/python
python3 build_trie.py
```

运行 tokenizer 仿真：

```bash
cd tknz/sim
./run_sim
```

当前仿真输入字符串写在 `tknz/sv/tknz_tb.sv` 中。

## Embedding 原型模块 (`ebd`)

`ebd/` 文件夹是在 tokenizer 后面增加的一层实验性模块。它会接收 tokenizer 输出的 token id，然后查找对应的 embedding，并计算相邻 token embedding 之间的点积相似度。

顶层数据流如下：

```text
输入 byte stream
    ↓
tknz_top
    ↓
token_id stream
    ↓
embedding_similarity
    ↓
输出相邻 token embedding 相似度
```

主要文件：

- `ebd_top.sv`：顶层模块，内部连接 tokenizer 和 embedding similarity。
- `ebd.sv`：实现 `embedding_similarity`。
- `ebd_tb.sv`：embedding 仿真 testbench。
- `python/export_embedding_tables.py`：从模型 `.bin` 中提取 embedding 权重并量化导出。

`embedding_similarity` 会记录相邻 token：

```text
(previous_token_id, current_token_id)
```

然后查出这两个 token 的 embedding 向量，恢复量化值，并计算点积相似度。

### embedding 表格式

`export_embedding_tables.py` 会从模型权重中导出：

- `embedding_q8_*.mem`：int8 量化后的 embedding 数值。
- `embedding_scale_*.mem`：每组 int8 对应的 fp32 scale。
- `embedding_meta.mem`：embedding 表的元数据。

当前 `embedding_meta.mem` 对应信息为：

```text
vocab_size       = 128256
embedding_dim    = 2048
exported_tokens  = 128256
rows_per_file    = 1024
group_size       = 64
scales_per_token = 32
```

这说明当前 embedding 表是按照 Llama 3.2 1B 的 embedding 维度 `2048` 导出的。

导出 embedding 表：

```bash
cd ebd/python
python3 export_embedding_tables.py
```

运行 embedding 仿真：

```bash
cd ebd/sim
./run_ebd
```

当前仿真输入字符串写在 `ebd/sv/ebd_tb.sv` 中，默认为 `king queen`。

## 从 1B 切换到 3B

Llama 3.2 1B 和 3B 的 tokenizer 是通用的，因此以下部分通常可以保持不变：

- `tokenizer.bin`
- `tokenizer.model`
- `tknz/sv/*`
- 由同一个 Llama 3.2 tokenizer 生成的 tokenizer `.mem` 文件

需要替换的是模型权重：

```bash
cd llama3.2.c
python3 export.py Llama-3.2-3B-Instruct.bin --hf meta-llama/Llama-3.2-3B-Instruct
```

如果使用 `ebd` 部分，还需要重新导出 embedding 表，因为 3B 的 embedding 权重和维度与 1B 不同。当前 1B 的 embedding 维度是 2048，换成 3B 后需要同步修改：

- `ebd/python/export_embedding_tables.py` 中的模型路径。
- `ebd/sv/ebd.sv` 中的 `EMBED_DIM` 参数。
- 重新生成 `embedding_q8_*.mem`。
- 重新生成 `embedding_scale_*.mem`。
- 重新生成 `embedding_meta.mem`。

## 关于可综合性

`tknz` 中的 tokenizer RTL 已经比较接近硬件结构，使用了 valid-ready 流式接口、FIFO 缓冲、pair 查表和并行 score 选择。

`ebd` 中的 embedding similarity 目前更偏仿真验证原型。它使用了 `shortreal`、动态 `$readmemh` 文件加载、通过字符串拼接文件名等写法。这些写法适合功能验证，但如果要真正上 FPGA，需要把 embedding 表固定映射到 ROM/BRAM 或外部存储接口中。

## 当前项目状态

- C 参考程序可以运行 Llama 3.2 模型。
- Tokenizer RTL 已实现 byte token 和 BPE merge 核心流程。
- Tokenizer 查表数据由 `tokenizer.bin` 生成。
- Embedding 原型可以接收 tokenizer 输出，并在仿真中计算相邻 token embedding 相似度。
- 从 1B 切换到 3B 时，主要更换模型权重并重新生成 embedding 表；tokenizer 逻辑可以继续复用。
