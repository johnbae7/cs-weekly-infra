#!/bin/bash
# kubeadm 노드 준비 스크립트 (컨트롤 플레인·워커 공통, Ubuntu 24.04 arm64)
#   1단계: 커널 모듈(overlay, br_netfilter)과 sysctl(IP 포워딩, 브리지 트래픽 iptables 통과)
#   2단계: containerd 2.x (Docker 공식 저장소의 containerd.io), cgroup 드라이버 systemd
#   3단계: kubeadm·kubelet·kubectl v1.37 (pkgs.k8s.io), apt-mark hold 로 버전 고정
#
# 사용법 (노드에 SSM Session Manager 로 접속한 뒤):
#   sudo bash node-prep.sh
# 그다음 컨트롤 플레인은 kubeadm init, 워커는 kubeadm join (docs 참고)
#
# 2026-12-03 컨트롤 플레인 1대 + 워커 2대에서 이 순서로 구축해 3대 모두 Ready 확인
set -euo pipefail

# 1단계: 커널 모듈과 sysctl
cat > /etc/modules-load.d/k8s.conf <<EOT
overlay
br_netfilter
EOT
modprobe overlay
modprobe br_netfilter
cat > /etc/sysctl.d/k8s.conf <<EOT
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOT
sysctl --system > /dev/null

# 저장소 등록: Docker(containerd), Kubernetes v1.37
apt-get update
apt-get install -y ca-certificates curl gpg apt-transport-https
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" > /etc/apt/sources.list.d/docker.list
curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.37/deb/Release.key | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.37/deb/ /' > /etc/apt/sources.list.d/kubernetes.list

# 2·3단계: 설치와 버전 고정
apt-get update
apt-get install -y containerd.io kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl

# containerd: 패키지 기본 설정은 CRI 플러그인이 꺼져 있으므로 기본값으로 새로 만들고 systemd cgroup 사용
containerd config default > /etc/containerd/config.toml
sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml
systemctl restart containerd
systemctl enable containerd
systemctl enable --now kubelet

echo "=== 확인 ==="
lsmod | grep -E 'overlay|br_netfilter'
sysctl net.ipv4.ip_forward
containerd --version
grep -n 'SystemdCgroup' /etc/containerd/config.toml
kubeadm version -o short
