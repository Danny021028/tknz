# Tokenizer 版本历史

当前正式版为 **v0.7.2**。完整的版本记录集中在 [tknz/history/VERSION_HISTORY.md](tknz/history/VERSION_HISTORY.md)。

| 版本 | 主要变化 |
| --- | --- |
| v0.7 | 将预计算的 BPE 合并关系压缩到一份 ROM |
| v0.7.1 | 用节点位置推导 token 长度，简化比较树 |
| v0.7.2 | 统一 FIFO 实现，简化合并控制和查表接口 |

正式版源码位于 [tknz/](tknz/)，旧版快照位于 [tknz/history/](tknz/history/)。
