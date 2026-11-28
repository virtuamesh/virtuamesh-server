# NOTICE / 分发与许可说明

本仓库（Dockerfile、入口脚本、GitHub Actions 工作流、文档）以 **Apache License 2.0** 授权。

但镜像内包含的 **VirtuaMesh Server 二进制**是厂商的闭源商业软件，**不适用** Apache-2.0，其使用受厂商最终用户许可协议（EULA，随安装包 `LICENSE.rtf` 提供）约束。

## 关键条款摘要（以官方 EULA 原文为准）

> VirtuaMesh grants you a non-exclusive, non-transferable license to install and run
> the VirtuaMesh Server software on computers you own or control, for the purpose of
> providing virtual mesh networking services.

即：EULA 授予的是「在你拥有或控制的计算机上安装并运行」的权利，**并未明确授予公开再分发（redistribution）的权利**。

## 因此，发布公开镜像前必须确认

1. **你是否是版权持有人或其授权方**。如果不是，把官方安装包打进公共镜像并推到 Docker Hub / GHCR，属于再分发二进制，存在许可风险。
2. 若你不是权利人，推荐以下两种合法做法：
   - **私有镜像**：仓库 / 镜像设为 private，仅供内部使用；
   - **只发 Dockerfile，不发二进制**：让使用者在构建时自行下载官方安装包（本仓库的 Dockerfile 就是这种形态——二进制在构建阶段才从官网拉取，仓库里不含任何厂商二进制）。
3. 公开镜像的仓库描述里要显著声明「非官方镜像 / unofficial」，避免被误认为厂商官方发行渠道。

## 本仓库不含厂商二进制

仓库里**没有**提交任何 `.tar.gz` / `.deb` / `.zip` 二进制，构建时才从 `download.virtuamesh.com` 下载。因此本仓库自身可以公开；把**构建产物**推到公开 registry 才是需要许可确认的那一步。

## 商标

VirtuaMesh 名称与标识归其权利人所有。本仓库仅作描述性使用，不代表官方背书。
