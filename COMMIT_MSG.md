git add -A && git commit -m "feat(ui,init,topics): ::time 日期范围RAG + style-boom隔离协议 + 渲染层整治

- ::time RAG: :VCPTimeRag YYYY-MM-DD [YYYY-MM-DD] 跨话题日期区间检索
- [style-boom]: HTML样式块双路径隔离，Nvim侧单空行，GUI侧正常渲染
- LSP符号感知替换: a键选项3，精准定位函数/类 + 局部重排版
- fix: strip_html步骤2.5块级标签翻译为换行，修复段落粘连
- fix: 空行压缩阈值收紧，compact_blank_lines三路径兜底"