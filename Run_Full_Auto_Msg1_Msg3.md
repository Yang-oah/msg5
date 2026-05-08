# Run_Full_Auto_Msg1_Msg3.m 说明文档

## 1. 脚本定位

`Run_Full_Auto_Msg1_Msg3.m` 是 **Msg1 → Msg3 全自动流水线总入口**。

它把两个已有脚本串起来：

- `PRACH_msg1_chunk_realign_opt.m`：负责 Msg1 / PRACH 检测
- `Auto_Decode_Msg3.m`：负责 Msg3 自动解码

设计目标：

1. 只暴露少量必要输入参数
2. 优先利用 **MAC CSV 先验** 驱动解码，减少假阳性 PRACH 对 Msg3 解码的污染
3. 在批量场景下自动完成：**检测、匹配、解码、汇总**

---

## 2. 一句话执行链

```text
Run_Full_Auto_Msg1_Msg3.m
  -> PRACH_msg1_chunk_realign_opt.m
  -> Auto_Decode_Msg3.m
```

---

## 3. 总体流程

```mermaid
flowchart TD

    %% ====== Nodes ======
    A([启动脚本])
    B[解析路径与输出目录]

    C{是否可复用现有 Msg1 CSV?}
    D[跳过 Msg1 检测]
    E[调用 PRACH_msg1_chunk_realign_opt.m]
    F[生成 Msg1 检测 CSV]

    G[读取 MAC CSV 与 Msg1 CSV]
    H[按 seq / preamble / 时间先验构建解码任务 jobs]
    I{存在可执行 matched 任务?}
    J([结束并提示检查门限 / 偏置])

    K[逐条构造 Msg3 解码候选 cfg]
    L[调用 Auto_Decode_Msg3.m]
    M{解码成功?}
    N[记录 summary 成功项]
    O[尝试下一候选 / 记录失败]

    P[写 summary CSV]
    Q([输出控制台摘要])

    %% ====== Flow ======
    A --> B --> C
    C -- 是 --> D --> G
    C -- 否 --> E --> F --> G

    G --> H --> I
    I -- 否 --> J
    I -- 是 --> K --> L --> M

    M -- 是 --> N --> P
    M -- 否 --> O --> P

    P --> Q

    %% ====== Styles ======
    classDef startEnd fill:#1f2937,color:#ffffff,stroke:#111827,stroke-width:2px
    classDef process fill:#dbeafe,color:#1e3a8a,stroke:#60a5fa,stroke-width:1.5px
    classDef decision fill:#fef3c7,color:#92400e,stroke:#f59e0b,stroke-width:2px
    classDef success fill:#dcfce7,color:#166534,stroke:#22c55e,stroke-width:1.5px
    classDef warn fill:#fee2e2,color:#991b1b,stroke:#ef4444,stroke-width:1.5px
    classDef output fill:#ede9fe,color:#5b21b6,stroke:#8b5cf6,stroke-width:1.5px

    class A,Q startEnd
    class B,D,E,F,G,H,K,L process
    class C,I,M decision
    class N success
    class J,O warn
    class P output
```

---

## 4. 输入与输出

### 4.1 核心输入

脚本最上方“用户输入区”主要参数：

| 参数 | 作用 |
|---|---|
| `binFile` | 上行 IQ 二进制文件 |
| `macLogCsv` | MAC 先验 CSV |
| `outputDir` | 输出目录 |
| `targetPreambleIdx` | 可选，只跑指定 preamble |
| `targetSeq` | 可选，只跑指定 seq |
| `reuseExistingMsg1Csv` | 是否直接复用已有 Msg1 CSV |
| `existingMsg1Csv` | 已有 Msg1 CSV 路径 |
| `autoSkipMsg1WhenCsvExists` | 若当前输出目录已有 Msg1 CSV，则自动跳过检测 |
| `hostToIqTimeBiasSec` | Host 日志时间到 IQ 时间的固定偏移 |
| `allowWeakMsg1Fallback` | 无可靠候选时，是否允许弱候选继续跑 Msg3 |
| `maxMsg1CandidatesPerSeq` | 每个 seq 最多保留多少个 Msg1 候选 |
| `manualLikeMsg3Mode` | 是否强制走“接近手工模式”的 Msg3 喂参方式 |
| `forceAcceptOnlyHintTbs` | 是否只接受 hint TBS |
| `maxJobsToDecode` | 最大解码任务数 |

### 4.2 Msg1 相关基础参数

| 参数 | 默认值 | 说明 |
|---|---:|---|
| `rawFs` | `30.72e6` | 原始采样率 |
| `detFs` | `15.36e6` | 检测采样率 |
| `decim` | `2` | 降采样倍率 |
| `ue.NULRB` | `50` | LTE 带宽相关配置 |
| `ue.DuplexMode` | `FDD` | 双工模式 |
| `chs.Format` | `0` | PRACH 格式 |
| `chs.FreqOffset` | `2` | 频域偏移 |
| `msg1SpeedPreset` | `balanced` | 检测速度档位 |
| `msg1BlindSearchProtection` | `light` | 盲搜保护等级 |
| `msg1MinReliableHitScoreForMsg3` | `0.12` | 可靠 Msg1 判定门限 |

### 4.3 主要输出

| 输出 | 说明 |
|---|---|
| `*-msg1.csv` | Msg1 检测结果 |
| `auto_msg3_jobs.csv` | 可选任务中间表，默认不落盘 |
| `auto_msg3_summary.csv` | Msg3 批量解码汇总表 |
| `pipeline.log` | 流水线日志 |
| `msg3_results/` | 可选 `.mat` 调试结果目录 |

---

## 4.4 输出结果详解（生成的文件）

脚本执行后，常见输出不止是“有文件”，更重要是**每个文件代表哪一层结果**。

### 4.4.1 `*-msg1.csv`

典型文件名：

```text
<runPrefix>-msg1.csv
```

来源：

- Stage-A 调用 `PRACH_msg1_chunk_realign_opt.m` 后生成
- 若开启复用，也可能直接沿用旧文件

作用：

- 保存 Msg1 / PRACH 检测结果
- 给 Stage-B 做候选匹配用

通常包含的信息：

- `time_sec`：检测到的 Msg1 时间
- `preamble_idx`：检测出的前导码编号
- `hit_score`：命中强度分数
- `timing_score`：时序相关分数
- `is_reliable_for_msg3`：是否适合继续送入 Msg3 解码

你可把它理解为：**Msg1 检测候选池**。

---

### 4.4.2 `auto_msg3_jobs.csv`

典型文件名：

```text
<runPrefix>-auto_msg3_jobs.csv
```

默认：

- `saveJobsCsv = false`
- 默认**不生成**

只有当你把：

```matlab
saveJobsCsv = true;
```

时才会写出。

作用：

- 保存 Stage-B 生成的中间任务表
- 用来排查：
  - 为什么某条 MAC 事件没有进入 Msg3
  - 为什么某条事件匹配到这个 Msg1 而不是另一个
  - 当前 `match_status` 到底是什么

重点字段：

- `seq`
- `preamble_idx`
- `expected_msg1_sec`
- `picked_msg1_sec`
- `time_err_sec`
- `msg1_hit_score`
- `msg1_timing_score`
- `msg1_is_reliable`
- `match_status`
- `bridge_policy_name`
- `bridge_reason_code`
- `msg3_frame / msg3_sf / msg3_rb_start / msg3_rb_count`

你可把它理解为：**Msg3 解码任务清单**。

---

### 4.4.3 `auto_msg3_summary.csv`

典型文件名：

```text
<runPrefix>-auto_msg3_summary.csv
```

来源：

- Stage-C 批量解码过程中持续刷新
- 全部结束后再写最终版

作用：

- 这是**最重要的最终结果文件**
- 看批量解码成功率，优先看这个

它回答 3 个核心问题：

1. 哪些任务成功解码
2. 成功时用了哪个候选、哪个策略、哪个接口变体
3. 失败时最佳相关值、最佳 delta、错误信息是什么

重点字段：

- `decode_ok`：是否成功
- `decode_status`：成功 / 失败 / 解码异常
- `decoded_hex`：最终解出的十六进制数据
- `selected_candidate_rank`：选中第几个候选
- `selected_policy_name`：最终策略
- `selected_interface_variant`：最终接口变体
- `best_corr`：最佳相关值
- `best_decode_delta`：最佳 delta
- `best_decode_tbs`：最佳 TBS
- `best_decode_rv`：最佳 RV
- `error_message`：异常信息

你可把它理解为：**最终战报**。

---

### 4.4.4 `pipeline.log`

典型文件名：

```text
<runPrefix>-pipeline.log
```

来源：

- 脚本启动即创建
- 全流程不断追加内容

作用：

- 保存完整流水线日志
- 包括：
  - 起始时间
  - 输入路径
  - Msg1 / Msg3 各阶段摘要
  - 每个候选的尝试参数
  - 错误信息

适合场景：

- 控制台输出太少，看不清细节
- 批量跑 overnight，第二天回溯问题
- 比较不同参数运行差异

你可把它理解为：**全流程黑匣子记录**。

---

### 4.4.5 `msg3_results/` 目录与 `.mat` 文件

典型目录名：

```text
<runPrefix>-msg3_results
```

默认：

- `saveMsg3ResultMat = false`
- 默认**不生成**

只有当你把：

```matlab
saveMsg3ResultMat = true;
```

时才会创建目录，并写入类似：

```text
seq_0001_pre_12_cand01.mat
seq_0001_pre_12_cand02.mat
```

作用：

- 保存每个候选解码的调试结果包
- 用于深度分析单条失败样本
- 适合研究：
  - 不同候选的 `corr` 差异
  - 不同接口变体的解码效果
  - 某次失败是否只是参数没喂对

你可把它理解为：**单候选级别调试证据**。

---

### 4.4.6 控制台输出

虽然不是文件，但也是结果的一部分。

控制台主要打印：

- 当前输入文件与输出目录
- Stage-A / B / C 进度
- 每条任务的匹配摘要
- 每个候选的尝试摘要
- 最终成功数 / 总数
- `buildConsoleSummaryTable(...)` 生成的简表

若 `quietMsg1Console` / `quietMsg3Console` 为 `true`，控制台更安静，细节主要进 `pipeline.log`。

---

### 4.4.7 一张表看懂全部输出

| 输出 | 默认是否生成 | 阶段 | 用途 | 重要程度 |
|---|---|---|---|---|
| `*-msg1.csv` | 是 | Stage-A | 保存 Msg1 检测结果 | 高 |
| `*-auto_msg3_jobs.csv` | 否 | Stage-B | 保存中间任务表 | 中 |
| `*-auto_msg3_summary.csv` | 是 | Stage-C | 保存最终解码汇总 | 最高 |
| `*-pipeline.log` | 是 | 全流程 | 保存完整日志 | 高 |
| `*-msg3_results/*.mat` | 否 | Stage-C | 保存候选级调试结果 | 调试时高 |

---

### 4.4.8 推荐排查顺序

若结果不对，建议按这个顺序看：

1. `auto_msg3_summary.csv`  
   先看成功没、失败在哪
2. `pipeline.log`  
   再看每个候选具体怎么试的
3. `auto_msg3_jobs.csv`（若已开启）  
   再看任务构建是否合理
4. `*-msg1.csv`  
   最后回看 Msg1 候选本身是否靠谱
5. `.mat` 调试包（若已开启）  
   深挖单条样本时再看

---

## 5. 三阶段逻辑

## 5.1 Stage-A：Msg1 检测

逻辑：

1. 先判断是否可以复用现有 Msg1 CSV
2. 若不可复用，则组装 `msg1Cfg`
3. 调 `runMsg1Detector(...)`
4. 内部再执行 `PRACH_msg1_chunk_realign_opt.m`

关键点：

- 若 `autoSkipMsg1WhenCsvExists=true`，且 CSV 与当前 `binFile` 匹配，则直接跳过
- 若 CSV 存在但不属于当前 bin，会拒绝复用
- 详细日志写文件，控制台只保留摘要（由 `quietMsg1Console` 控制）

---

## 5.2 Stage-B：MAC 先验与 Msg1 结果合并

核心函数：`buildDecodeJobs(...)`

它做四件事：

1. 读取 `MAC CSV` 与 `Msg1 CSV`
2. 提取关键列，例如：
   - `seq`
   - `preamble_index`
   - `tc_rnti_hex`
   - `msg3_target_frame/subframe`
   - `msg3_rb_start`
   - `msg3_count/msg3_rb_count`
   - `timing_offset`
   - `msg1_timestamp`
3. 估算 `expected_msg1_sec` 与 `expected_msg1_sec_iq`
4. 为每条 MAC 记录分配一个或多个 Msg1 候选，形成待解码任务

### 5.2.1 匹配原则

脚本不是“看见 PRACH 就解 Msg3”，而是：

- 先按 **preamble** 聚类
- 再按 **MAC 事件出现次序** 与 **检测结果出现次序** 做桥接
- 优先可靠候选，再视配置决定是否回退到弱候选
- 每个事件保留有限个候选，供 Msg3 阶段轮流试探

```mermaid
flowchart TD

    A[MAC 事件集<br/>同一 preamble]
    B[Msg1 检测集<br/>同一 preamble]

    C{存在 reliable 候选?}
    D[选择 reliable 候选]
    E[回退到 weak 候选]
    F[标记 weak_only / no_prach]

    G[按次序与分数排序]
    H[确定 primary 候选]
    I[保留备选 candidate]

    A --> B --> C
    C -- 有 --> D --> G
    C -- 无且允许 fallback --> E --> G
    C -- 无且不允许 fallback --> F
    G --> H --> I

    classDef process fill:#e0f2fe,color:#0c4a6e,stroke:#38bdf8,stroke-width:1.5px
    classDef decision fill:#fef3c7,color:#92400e,stroke:#f59e0b,stroke-width:2px
    classDef danger fill:#fee2e2,color:#991b1b,stroke:#ef4444,stroke-width:1.5px
    classDef output fill:#dcfce7,color:#166534,stroke:#22c55e,stroke-width:1.5px

    class A,B,D,E,G process
    class C decision
    class F danger
    class H,I output
```

### 5.2.2 `match_status` 常见含义

| 状态 | 含义 |
|---|---|
| `matched_reliable` | 匹配到可靠 Msg1 候选 |
| `matched_weak` | 未命中可靠候选，但用弱候选继续 |
| `weak_only` | 只有弱候选，但当前策略不允许回退 |
| `no_prach_same_preamble` | 同一 preamble 下未找到可用 Msg1 |

---

## 5.3 Stage-C：批量 Msg3 解码

对每条 `matched*` 任务：

1. 从 `cfgCell{rowIdx}` 取出候选配置列表
2. 每个候选生成一组 Msg3 解码参数
3. 调 `runMsg3Decoder(...)`
4. 内部执行 `Auto_Decode_Msg3.m`
5. 若某候选成功，则立即采用
6. 若都失败，则从失败候选中选 `best_corr` 最大者记入汇总

### 5.3.1 候选配置来源

每个任务不只喂一个配置，而是可能产生多组桥接配置：

- `manual_baseline`
- `heuristic`
- `delay11`
- `rb1`
- 以及若干去重后的组合变体

这部分由以下函数负责：

- `buildMsg3BridgePolicyCfgs`
- `applyMsg3BridgeSettings`
- `buildMsg3InterfaceVariantCfgs`
- `dedupeInterfaceCfgs`

目的：**同一条任务，多种 Msg3 接口参数尝试，提升自动批跑成功率。**

---

## 6. 关键数据结构

## 6.1 `jobs` 表

`jobs` 是 Stage-B 生成的任务表，重要字段包括：

| 字段 | 含义 |
|---|---|
| `seq` | MAC 序号 |
| `preamble_idx` | 前导码编号 |
| `preamble_occ_idx` | 该 preamble 在 MAC 中第几次出现 |
| `expected_msg1_sec` | 从 MAC 日志推算的 Msg1 时间 |
| `expected_msg1_sec_iq` | 加上 Host→IQ 偏置后的 Msg1 时间 |
| `picked_msg1_sec` | 选中的 Msg1 检测时间 |
| `time_err_sec` | 选中检测与先验时间的误差 |
| `msg1_hit_score` | Msg1 检测强度分数 |
| `msg1_timing_score` | Msg1 时序分数 |
| `msg1_is_reliable` | 是否可靠候选 |
| `match_status` | 匹配状态 |
| `bridge_policy_name` | Msg1→Msg3 桥接策略名 |
| `bridge_reason_code` | 采用该候选的原因 |
| `tc_rnti_hex` | 目标 RNTI |
| `msg3_frame/sf` | Msg3 目标 frame/subframe |
| `msg3_rb_start/rb_count` | Msg3 RB 配置 |
| `timing_offset_cmd` | timing offset |

## 6.2 `summary` 表

`summary` 是最终结果表，除任务字段外，还会追加：

| 字段 | 含义 |
|---|---|
| `selected_candidate_rank` | 最终采用第几个候选 |
| `selected_policy_name` | 最终采用策略 |
| `selected_interface_variant` | 最终采用接口变体 |
| `decode_ok` | 是否解码成功 |
| `decode_status` | 解码状态 |
| `decoded_hex` | 解码出的十六进制内容 |
| `best_corr` | 最佳相关值 |
| `best_decode_delta` | 最优 delta |
| `best_decode_tbs` | 最优 TBS |
| `best_decode_rv` | 最优 RV |
| `best_decode_rb_start/rb_count` | 最终使用的 RB |
| `msg3_log_path` | 日志路径 |
| `msg3_result_mat_path` | 调试结果路径 |
| `error_message` | 异常信息 |

---

## 7. 主要函数职责表

| 函数 | 作用 |
|---|---|
| `resolveBinFile` | 解析或弹窗选择 `.bin` |
| `resolveMacCsv` | 解析或弹窗选择 MAC CSV |
| `resolveOutputDir` | 解析输出目录 |
| `isMsg1CsvSafeToReuse` | 判断 Msg1 CSV 是否可安全复用 |
| `runMsg1Detector` | 执行 Msg1 检测阶段 |
| `runMsg3Decoder` | 执行 Msg3 解码阶段 |
| `buildDecodeJobs` | 生成批量解码任务 |
| `assignPrachCandidates` | 为 MAC 事件分配 Msg1 主候选 |
| `buildCandidateOrder` | 生成候选优先级列表 |
| `buildMsg3BridgePolicyCfgs` | 构造 Msg3 多组桥接配置 |
| `inferMsg3DelayMs` | 估算 Msg3 延迟 |
| `estimateMsg1RelativeSec` | 从 MAC 时间戳估算 Msg1 相对秒 |
| `buildConsoleSummaryTable` | 生成最终控制台摘要 |

---

## 8. 关键设计思想

## 8.1 为什么要先做 Msg1，再做 Msg3

因为 Msg3 解码依赖较强先验：

- 对应哪次随机接入事件
- 对应哪个 preamble
- 对应哪个时间点
- 对应哪个 RNTI / frame / subframe / RB

若直接盲解 Msg3，误解概率高、成本大。

## 8.2 为什么要用 MAC CSV 驱动

MAC CSV 提供了强先验：

- `seq`
- `preamble`
- `msg1_timestamp`
- `msg3_target_frame/subframe`
- `msg3_rb_start/rb_count`
- `timing_offset`
- `RNTI`

脚本把这些先验与 Msg1 检测结果结合，可显著降低“假 preamble 触发错误 Msg3 解码”的概率。

## 8.3 为什么要保留弱候选 fallback

真实数据常出现：

- 检测分数不够漂亮
- 可靠性门限偏严
- 但实际上仍可能解出 Msg3

所以脚本允许：

- 先用 reliable 候选
- 不够时退到 weak 候选
- 再通过 Msg3 真实解码结果做最终裁决

这属于“前端保守 + 后端验证”的折中方案。

---

## 9. 典型运行方式

### 9.1 最简方式

直接运行脚本，弹窗选文件：

```matlab
Run_Full_Auto_Msg1_Msg3
```

### 9.2 批量自动方式

预先填好：

- `binFile`
- `macLogCsv`
- `outputDir`

然后直接执行。

### 9.3 调试方式

可重点调整：

- `hostToIqTimeBiasSec`
- `allowWeakMsg1Fallback`
- `maxMsg1CandidatesPerSeq`
- `manualLikeMsg3Mode`
- `msg1SpeedPreset`
- `msg1BlindSearchProtection`
- `msg1MinReliableHitScoreForMsg3`

---

## 10. 常见问题

### 10.1 没有任务进入 Msg3

可能原因：

1. `Msg1 CSV` 没有检测到对应 preamble
2. `hostToIqTimeBiasSec` 偏差不对
3. `allowWeakMsg1Fallback=false` 导致弱候选被挡掉
4. `MAC CSV` 关键列缺失或列名不匹配

脚本中 `suggestBiasIfPossible(...)` 会在部分场景下给出建议偏置。

### 10.2 Msg3 全失败

优先检查：

- `manualLikeMsg3Mode`
- `msg3_rb_count` 来源是否合理
- `msg3_delay_ms` 推断是否偏移
- `hostToIqTimeBiasSec` 是否正确
- `summary.csv` 中 `best_corr / best_delta / interface_variant`

### 10.3 旧 Msg1 CSV 被错误复用

脚本已做保护：

- `isMsg1CsvSafeToReuse(...)` 会校验 CSV 是否属于当前 `binFile`
- 不匹配时拒绝自动复用



---

## 11. 结论

`Run_Full_Auto_Msg1_Msg3.m` 本质是一个 **RACH 自动处理编排器**。

它不直接重写 Msg1 / Msg3 算法，而是把：

- 输入文件选择
- 路径与日志管理
- Msg1 检测复用
- MAC 先验融合
- 候选排序
- 多策略 Msg3 试探
- 汇总结果落盘

统一收口到一个入口脚本里。

若你要继续维护它，最值得优先关注的区域是：

1. `用户输入区`：决定外部接口
2. `buildDecodeJobs(...)`：决定任务构造正确性
3. `assignPrachCandidates(...)`：决定 Msg1 候选桥接逻辑
4. `buildMsg3BridgePolicyCfgs(...)`：决定 Msg3 尝试策略
5. `summary.csv`：决定最终结果可解释性

