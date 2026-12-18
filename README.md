# 个人学习 APP（iOS 原生）

只给自己用的学习 APP：六科（语文/数学/英语/物理/化学/生物）资料库、错题本、间隔复习、AI 分析。
Swift + SwiftUI + SwiftData 本地存储，最低 iOS 17。

## 构建与安装
- GitHub Actions 云 Mac 编译未签名 IPA（`.github/workflows/build-ipa.yml`，XcodeGen 生成工程）
- 每次推送 main 自动构建，产物在 Releases 里下载 `PersonalStudyApp-unsigned.ipa`
- 用全能签签名后安装到 iPhone

## 数据安全
- 全部数据存本地；设置页可导出/导入单文件备份（含原图）
- 自签重装前先导出备份，装好后导入恢复

## 文档
- `docs/需求与方案.md` 完整需求与分版计划
- `docs/设计规范.md` UI 设计定稿
