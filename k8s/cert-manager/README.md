# cert-manager (HTTPS 인증서)

`cs.1pk.kr` 인증서를 Let's Encrypt에서 받아 Secret에 저장하고, 만료 30일 전에 자동으로 갱신합니다.
Traefik이 이 Secret으로 443에서 TLS를 종료하고 안쪽(frontend·backend)에는 http로 전달합니다.

## 설치 (2026-12-10)

```bash
helm repo add jetstack https://charts.jetstack.io
helm upgrade --install cert-manager jetstack/cert-manager --version v1.21.3 \
  -n cert-manager --create-namespace --set crds.enabled=true --wait
kubectl apply -f k8s/cert-manager/cluster-issuers.yaml
kubectl get clusterissuer   # READY True 2개
```

- `crds.enabled=true`: Certificate·ClusterIssuer 같은 리소스 정의(CRD)를 차트가 함께 설치합니다.
- 발급자는 2개입니다. `letsencrypt-staging`(시험용, 브라우저가 믿지 않는 인증서)으로 과정이 성공하는지 먼저 보고 `letsencrypt-prod`로 바꿉니다. 운영 서버는 같은 도메인 조합 발급이 일주일에 5번까지라 시행착오를 스테이징에서 합니다.

## 인증서 발급 흐름 (HTTP-01)

1. 앱 차트의 `Certificate`(`k8s/cs-weekly/templates/certificate.yaml`)가 `cs.1pk.kr` 인증서를 요청
2. cert-manager가 Let's Encrypt에 주문 → 확인용 토큰을 받음
3. cert-manager가 `cs-weekly` 네임스페이스에 임시 Pod와 Ingress(`/.well-known/acme-challenge/<토큰>`)를 만듦
4. Let's Encrypt가 인터넷에서 `http://cs.1pk.kr/.well-known/acme-challenge/<토큰>`(80번)에 접속해 값 확인
5. 발급된 인증서·개인 키를 Secret `cs-weekly-tls`에 저장, 임시 Pod·Ingress 삭제

그래서 80번은 HTTPS 전환 뒤에도 열어 둡니다(갱신 때 다시 확인함).

## 상태 확인

```bash
kubectl -n cs-weekly get certificate,certificaterequest,order,challenge
kubectl -n cs-weekly describe certificate cs-weekly          # Events 에 실패 이유
kubectl -n cs-weekly get secret cs-weekly-tls -o jsonpath='{.data.tls\.crt}' | base64 -d \
  | openssl x509 -noout -issuer -subject -dates                # 발급자·도메인·만료일
```
