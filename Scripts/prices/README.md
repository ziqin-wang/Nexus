# 价格包构建任务

NEXUS 的价格来自一张公开价格表。应用自带一份（`Sources/NexusCore/Prices.json`）。这个文件夹里的脚本能每天从厂商官方页面重新生成这张表并签名，由你自己的发布渠道提供给应用。

**现状：代码和离线测试已完成，任务没有启用，也没有发布过任何价格包。** 应用里的 `PricePackage.channel` 是空的，所以应用不会为它发出任何请求。

## 它做什么

1. 读取三个官方价格页：[OpenAI](https://developers.openai.com/api/docs/pricing)、[Anthropic](https://platform.claude.com/docs/en/about-claude/pricing)、[Google](https://ai.google.dev/gemini-api/docs/pricing)。
2. 读取两份汇率：欧洲央行参考汇率、加拿大央行日均汇率（含新台币），互相核对。
3. 用两份开源价格表（LiteLLM、models.dev）做旁证。它们只能证实或质疑官方价格，不能替代。
4. 与上一次的表合并，写出 `prices.json`、`held.json`（待确认的变价）、`report.md`；给了密钥就再写签名后的 `package.json`。

任务在服务器上运行，每次读取同样的公开页面、输出全部模型，不接触任何用户设备、账号或用量。

## 什么情况下采信

| 情况 | 处理 |
| --- | --- |
| 官方价格没变 | 只更新核验日期 |
| 官方价格变了，旁证一致 | 立即采用，旧价存为历史，生效日记为首次看到的那天 |
| 官方价格变了，没有旁证 | 连续 3 天不变才采用 |
| 变化达到 10 倍 | 没有旁证就一直不采用 |
| 新模型 | 直接采用；旁证给出不同价格时等 3 天 |
| 价格为 0、缓存价高于输入价等 | 不采用 |
| 页面改版、单位变化、缺列、同一模型出现两次 | 整页不采用，保留旧价 |
| 超过三分之一的模型同时变价且无旁证，或已知模型大半消失 | 视为页面读错，整页不采用 |
| 模型从页面消失 | 保留最后价格和核验日期 |
| 页面预告了新价格（“starting …”） | 按预告日期生效；预告撤回则恢复 |
| 单个来源不可用 | 其余照常；三个官方页都读不到时不产出 |

所有保留和拒绝都写进 `report.md`。

## 离线试跑

把页面存成文件，文件名就是来源名（`anthropic`、`openai`、`google`、`litellm`、`models.dev`、`ecb`、`bank-of-canada`，缺哪个都行）：

```bash
python3 Scripts/prices/build.py --base Sources/NexusCore/Prices.json --pages <文件夹> --out <输出文件夹>
```

运行测试：

```bash
python3 -B -m unittest discover -s Scripts/prices
```

## 启用步骤（需要你本人完成）

1. 在自己的电脑上生成密钥对。私钥不要放进仓库。

   ```bash
   openssl genpkey -algorithm ed25519 -out prices-key.pem
   ```

2. 把 `prices-key.pem` 的内容存为仓库 Secret `PRICES_KEY`。
3. 把 `publish-prices.yml` 放进 `.github/workflows/`，手动运行一次且不勾选 publish，查看报告。**这一步不能省**：Anthropic 页面的格式核对过原文；OpenAI 和 Google 页面只查到了摘要，解析规则没有对真实页面跑过。
4. 报告正常后勾选 publish 运行。结果推送到 `prices` 分支，日志末尾会打印公钥。
5. 在 `PricePackage.channel` 填入 `package.json` 的地址和公钥，发布新版应用。

应用端会核对签名、版本先后和内容，不通过就继续用手上的表。换密钥需要随应用发布新公钥。

## 更新应用自带的表

发版前可以用同一脚本生成 `prices.json`，看过报告后覆盖 `Sources/NexusCore/Prices.json`。也可以直接改这个文件：核验日期更新的条目优先于已发布的包。
