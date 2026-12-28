# 本机组装与云端签名

原有 build-sign.yml 只传 version 时仍在 macos-26 上编译并签名。以下路径用于构建机已完成编译的情况，正式版和 Beta 共用。只在审核合并且获准发版后运行上传步骤。

## 构建机

从已确认的干净提交，在源码仓库根目录运行，版本号不带 v。

```bash
.github/scripts/ci-build-dmg.sh "$VERSION" --assemble
```

末行给出 SHA-256 和 unsigned.zip 路径。包中有两套独立 App 和记录版本、Git 提交的 source.json。构建机只需 Swift、Xcode 和 Python 3，无需签名证书、Apple API 密钥或上传权限。保留构建机的摘要，独立核对交接文件。摘要可校验传输完整性，不能证明二进制来自指定源码，只接收可信构建机的包。

Mini 接入留待后续。仍从 mac-builds 主检出走双盘检查与队列，当前适配器使用旧补丁生成自己的产物，不能直接当作这里的 unsigned.zip。

## 发版机

从已与远端同步的 develop 执行。提前核对同版本没有正在运行的签名任务，现有并发策略会取消同版本旧任务。

```bash
bash scripts/request-cloud-sign.sh "$VERSION" "$ZIP_PATH" "$EXPECTED_SHA256"
```

脚本先在本机核验包，再上传到独立的 unsigned- 开头的临时草稿。该草稿没有 release-meta.json，自动发布会忽略它。保留脚本打印的草稿名，切勿公开。通过资产 ID 和构建机摘要触发 build-sign.yml。Intel 托管节点在导入证书前再次校验摘要、版本、提交和包结构，再用原团队证书签名、公证、装订并检查 Gatekeeper。失败时检查该次日志，不自动切换证书或回退到本地签名。

确认该次运行成功、版本和 headSha 与当前 develop 一致后，从外层项目目录衔接原流程。Beta 仍按原流程追加 --beta，执行后会直接发布到站点。

```bash
RELEASE_RUN_ID="$RUN_ID" ./scripts/release-stage.sh --ci "$VERSION" ".release/v$VERSION-notes.md"
```

正式版仍由 auto-release.yml 处理带发布元数据的正式草稿。签名完成后单独核对并移除此次临时传输草稿，保留正式草稿及发行记录。
