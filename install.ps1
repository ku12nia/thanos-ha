# ==============================================================================
# Script: install.ps1 (FINAL)
# Deskripsi: Automasi Setup Lab Prometheus + Thanos + MinIO + Grafana + Argo CD
# Target: Docker Desktop Built-in Kubernetes
# ==============================================================================

$ErrorActionPreference = "Stop"
$ProjectRoot = $PSScriptRoot
$EnvFile = Join-Path $ProjectRoot ".env"
$ManifestsDir = Join-Path $ProjectRoot "manifests"

function Write-Phase {
    param([string]$Message)
    Write-Host "`n==================================================================" -ForegroundColor Cyan
    Write-Host " $Message" -ForegroundColor Cyan
    Write-Host "==================================================================" -ForegroundColor Cyan
}

function Write-Step {
    param([string]$Message)
    Write-Host "[+] $Message" -ForegroundColor Green
}

# ==============================================================================
# PHASE 0: Load .env & Validasi Prasyarat Tools
# ==============================================================================
Write-Phase "PHASE 0: Load Konfigurasi .env & Validasi CLI"

if (-Not (Test-Path $EnvFile)) {
    throw "File .env tidak ditemukan di $EnvFile. Pastikan file .env sudah dibuat."
}

Get-Content $EnvFile | ForEach-Object {
    $line = $_.Trim()
    if ($line -and -not $line.StartsWith("#")) {
        $parts = $line -split "=", 2
        if ($parts.Length -eq 2) {
            $cleanVal = $parts[1].Trim().Trim('"').Trim("'")
            [Environment]::SetEnvironmentVariable($parts[0].Trim(), $cleanVal, "Process")
        }
    }
}

if ([string]::IsNullOrWhiteSpace($env:HOST_ARGOCD)) {
    [Environment]::SetEnvironmentVariable("HOST_ARGOCD", "argocd.local", "Process")
}
if ([string]::IsNullOrWhiteSpace($env:ARGOCD_PASSWORD)) {
    throw "Variabel 'ARGOCD_PASSWORD' belum diisi di file .env."
}
Write-Step "Variabel dari .env berhasil dimuat."

$RequiredTools = @("docker", "kubectl", "helm")
foreach ($tool in $RequiredTools) {
    if (-Not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "Tool '$tool' tidak ditemukan di PATH. Harap install terlebih dahulu."
    }
}

docker info > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "Docker Desktop belum berjalan. Silakan jalankan Docker Desktop terlebih dahulu."
}
Write-Step "Docker Engine dan CLI (docker, kubectl, helm) siap."

# ==============================================================================
# PHASE 1: Validasi Cluster & Namespace
# ==============================================================================
Write-Phase "PHASE 1: Validasi Cluster ($env:KUBE_CONTEXT) & Namespace"

kubectl config use-context $env:KUBE_CONTEXT | Out-Null
kubectl cluster-info > $null 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "Kubernetes di Docker Desktop belum aktif."
}

foreach ($ns in @($env:NAMESPACE, "argocd")) {
    $NsExists = kubectl get namespace $ns --ignore-not-found
    if (-Not $NsExists) {
        kubectl create namespace $ns | Out-Null
    }
}
Write-Step "Cluster '$env:KUBE_CONTEXT', namespace '$env:NAMESPACE', dan 'argocd' siap."

# ==============================================================================
# PHASE 2: Generate Manifests & Values YAML
# ==============================================================================
Write-Phase "PHASE 2: Generate Manifest YAML & Helm Values"

if (-Not (Test-Path $ManifestsDir)) {
    New-Item -ItemType Directory -Path $ManifestsDir | Out-Null
}

# 1. Manifest MinIO (Deployment, Service & Bucket Init Job)
$MinioManifestPath = Join-Path $ManifestsDir "minio-stack.yaml"
$MinioManifestContent = @"
apiVersion: apps/v1
kind: Deployment
metadata:
  name: $env:RELEASE_MINIO
  namespace: $env:NAMESPACE
spec:
  selector:
    matchLabels:
      app: $env:RELEASE_MINIO
  strategy:
    type: Recreate
  template:
    metadata:
      labels:
        app: $env:RELEASE_MINIO
    spec:
      containers:
        - name: minio
          image: $env:MINIO_IMAGE
          args:
            - server
            - /data
            - --console-address
            - ":9001"
          env:
            - name: MINIO_ROOT_USER
              value: "$env:MINIO_ROOT_USER"
            - name: MINIO_ROOT_PASSWORD
              value: "$env:MINIO_ROOT_PASSWORD"
          ports:
            - containerPort: 9000
              name: api
            - containerPort: 9001
              name: console
          resources:
            requests:
              memory: "$env:MINIO_MEM_REQUEST"
            limits:
              memory: "$env:MINIO_MEM_LIMIT"
          volumeMounts:
            - name: data
              mountPath: /data
      volumes:
        - name: data
          emptyDir: {}
---
apiVersion: v1
kind: Service
metadata:
  name: $env:RELEASE_MINIO
  namespace: $env:NAMESPACE
spec:
  selector:
    app: $env:RELEASE_MINIO
  ports:
    - name: api
      port: 9000
      targetPort: 9000
    - name: console
      port: 9001
      targetPort: 9001
---
apiVersion: batch/v1
kind: Job
metadata:
  name: minio-create-bucket
  namespace: $env:NAMESPACE
spec:
  template:
    spec:
      restartPolicy: OnFailure
      containers:
        - name: mc
          image: $env:MINIO_CLI_IMAGE
          env:
            - name: AWS_ACCESS_KEY_ID
              value: "$env:MINIO_ROOT_USER"
            - name: AWS_SECRET_ACCESS_KEY
              value: "$env:MINIO_ROOT_PASSWORD"
            - name: AWS_DEFAULT_REGION
              value: "us-east-1"
          command:
            - /bin/sh
            - -c
            - |
              until aws --endpoint-url http://$env:RELEASE_MINIO`:9000 s3 ls; do sleep 2; done;
              aws --endpoint-url http://$env:RELEASE_MINIO`:9000 s3 mb s3://$env:MINIO_BUCKET || true;
"@
Set-Content -Path $MinioManifestPath -Value $MinioManifestContent -Encoding UTF8

# 2. Secret Object Storage untuk Thanos
$ObjstoreSecretPath = Join-Path $ManifestsDir "thanos-objstore-secret.yaml"
$ObjstoreSecretContent = @"
apiVersion: v1
kind: Secret
metadata:
  name: thanos-objstore-config
  namespace: $env:NAMESPACE
type: Opaque
stringData:
  objstore.yml: |
    type: S3
    config:
      bucket: "$env:MINIO_BUCKET"
      endpoint: "$env:RELEASE_MINIO.$env:NAMESPACE.svc.cluster.local:9000"
      access_key: "$env:MINIO_ROOT_USER"
      secret_key: "$env:MINIO_ROOT_PASSWORD"
      insecure: true
"@
Set-Content -Path $ObjstoreSecretPath -Value $ObjstoreSecretContent -Encoding UTF8

# 3. Helm Values Kube-Prometheus Stack (Disable nodeExporter untuk Docker Desktop)
$PromValuesPath = Join-Path $ManifestsDir "prom-values.yaml"
$PromValuesContent = @"
nodeExporter:
  enabled: false

prometheus:
  prometheusSpec:
    replicas: $env:PROM_REPLICAS
    retention: $env:PROM_RETENTION
    replicaExternalLabelName: "replica"
    prometheusExternalLabelName: "cluster"
    externalLabels:
      cluster: "$env:KUBE_CONTEXT"
    resources:
      requests:
        cpu: "$env:PROM_CPU_REQUEST"
        memory: "$env:PROM_MEM_REQUEST"
      limits:
        cpu: "$env:PROM_CPU_LIMIT"
        memory: "$env:PROM_MEM_LIMIT"
    thanos:
      objectStorageConfig:
        existingSecret:
          name: thanos-objstore-config
          key: objstore.yml
  thanosService:
    enabled: true
  thanosServiceMonitor:
    enabled: true
"@
Set-Content -Path $PromValuesPath -Value $PromValuesContent -Encoding UTF8

# 4. Helm Values Thanos (Official Quay.io Image + Anti-OOM StoreGateway)
$ThanosValuesPath = Join-Path $ManifestsDir "thanos-values.yaml"
$ThanosValuesContent = @"
global:
  security:
    allowInsecureImages: true

image:
  registry: $env:THANOS_IMAGE_REGISTRY
  repository: $env:THANOS_IMAGE_REPO
  tag: $env:THANOS_IMAGE_TAG

existingObjstoreSecret: "thanos-objstore-config"

query:
  enabled: true
  dnsDiscovery:
    enabled: true
    sidecarsService: "$env:RELEASE_PROM-kube-prometheus-thanos-discovery"
    sidecarsNamespace: "$env:NAMESPACE"
  resources:
    requests:
      memory: "$env:THANOS_QUERY_MEM_REQUEST"
    limits:
      memory: "$env:THANOS_QUERY_MEM_LIMIT"

queryFrontend:
  enabled: false

storegateway:
  enabled: true
  resources:
    requests:
      memory: "$env:THANOS_STORE_MEM_REQUEST"
    limits:
      memory: "$env:THANOS_STORE_MEM_LIMIT"

compactor:
  enabled: true
  retentionResolutionRaw: 30d
  retentionResolution5m: 90d
  retentionResolution1h: 1y
  resources:
    requests:
      memory: "$env:THANOS_COMPACTOR_MEM_REQUEST"
    limits:
      memory: "$env:THANOS_COMPACTOR_MEM_LIMIT"
"@
Set-Content -Path $ThanosValuesPath -Value $ThanosValuesContent -Encoding UTF8

# 5. Ingress Manifest untuk Thanos Query, Grafana, dan MinIO Console
$IngressPath = Join-Path $ManifestsDir "monitoring-ingress.yaml"
$IngressContent = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: monitoring-ingress
  namespace: $env:NAMESPACE
  annotations:
    nginx.ingress.kubernetes.io/proxy-body-size: "50m"
spec:
  ingressClassName: nginx
  rules:
    - host: $env:HOST_THANOS
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $env:RELEASE_THANOS-query
                port:
                  number: 9090
    - host: $env:HOST_GRAFANA
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $env:RELEASE_PROM-grafana
                port:
                  number: 80
    - host: $env:HOST_MINIO
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: $env:RELEASE_MINIO
                port:
                  number: 9001
"@
Set-Content -Path $IngressPath -Value $IngressContent -Encoding UTF8

# 6. Helm Values & Ingress Manifest untuk Argo CD (Ringan + HTTP behind Ingress)
$ArgoValuesPath = Join-Path $ManifestsDir "argocd-values.yaml"
$ArgoValuesContent = @"
configs:
  params:
    server.insecure: true

dex:
  enabled: false

notifications:
  enabled: false

applicationSet:
  enabled: false

controller:
  resources:
    requests:
      memory: "256Mi"
    limits:
      memory: "512Mi"

server:
  resources:
    requests:
      memory: "128Mi"
    limits:
      memory: "256Mi"

repoServer:
  resources:
    requests:
      memory: "128Mi"
    limits:
      memory: "256Mi"
"@
Set-Content -Path $ArgoValuesPath -Value $ArgoValuesContent -Encoding UTF8

$ArgoIngressPath = Join-Path $ManifestsDir "argocd-ingress.yaml"
$ArgoIngressContent = @"
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: argocd-ingress
  namespace: argocd
  annotations:
    nginx.ingress.kubernetes.io/backend-protocol: "HTTP"
spec:
  ingressClassName: nginx
  rules:
    - host: $env:HOST_ARGOCD
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: argocd-server
                port:
                  number: 80
"@
Set-Content -Path $ArgoIngressPath -Value $ArgoIngressContent -Encoding UTF8

Write-Step "Seluruh manifest YAML (MinIO, Secret, Values, Ingress, dan Argo CD) berhasil di-generate."

# ==============================================================================
# PHASE 3: Update Helm Repositories & Install Ingress-Nginx
# ==============================================================================
Write-Phase "PHASE 3: Helm Repositories & Ingress-Nginx Controller"

helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx --force-update
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
helm repo add bitnami https://charts.bitnami.com/bitnami --force-update
helm repo add argo https://argoproj.github.io/argo-helm --force-update
helm repo update

Write-Step "Memastikan Ingress-Nginx Controller terpasang..."
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx `
    --namespace ingress-nginx --create-namespace `
    --set controller.service.type=LoadBalancer `
    --wait --timeout 5m

# ==============================================================================
# PHASE 4: Deploy MinIO & Secret Object Storage
# ==============================================================================
Write-Phase "PHASE 4: Deploy MinIO Object Storage & Secret"

kubectl delete job minio-create-bucket -n $env:NAMESPACE --ignore-not-found | Out-Null
kubectl apply -f $MinioManifestPath
kubectl apply -f $ObjstoreSecretPath

Write-Step "Menunggu Pod MinIO siap (Ready)..."
kubectl wait --for=condition=ready pod -l app=$env:RELEASE_MINIO -n $env:NAMESPACE --timeout=180s
Write-Step "Menunggu Job pembuatan bucket '$env:MINIO_BUCKET' selesai..."
kubectl wait --for=condition=complete job/minio-create-bucket -n $env:NAMESPACE --timeout=180s
Write-Step "MinIO dan bucket '$env:MINIO_BUCKET' siap digunakan."

# ==============================================================================
# PHASE 5: Deploy Kube-Prometheus Stack, Thanos, Argo CD & Ingress
# ==============================================================================
Write-Phase "PHASE 5: Deploy Kube-Prometheus Stack, Thanos, Argo CD & Ingress"

Write-Step "Deploying Kube-Prometheus Stack..."
helm upgrade --install $env:RELEASE_PROM prometheus-community/kube-prometheus-stack `
    --namespace $env:NAMESPACE `
    -f $PromValuesPath `
    --wait --timeout 10m

Write-Step "Deploying Thanos ($env:THANOS_IMAGE_REGISTRY/$env:THANOS_IMAGE_REPO`:$env:THANOS_IMAGE_TAG)..."
helm upgrade --install $env:RELEASE_THANOS bitnami/thanos `
    --namespace $env:NAMESPACE `
    -f $ThanosValuesPath `
    --wait --timeout 10m

# Restart storegateway jika sebelumnya sempat CrashLoopBackOff sebelum MinIO siap
kubectl delete pod -l app.kubernetes.io/component=storegateway -n $env:NAMESPACE --ignore-not-found | Out-Null

Write-Step "Menerapkan Monitoring Ingress rules..."
kubectl apply -f $IngressPath

Write-Step "Deploying Argo CD..."
helm upgrade --install argocd argo/argo-cd `
    --namespace argocd --create-namespace `
    -f $ArgoValuesPath `
    --wait --timeout 10m

kubectl apply -f $ArgoIngressPath

# Sinkronkan password admin Argo CD dengan ARGOCD_PASSWORD dari .env
$BcryptOutput = kubectl exec -n argocd deploy/argocd-server -- argocd account bcrypt --password $env:ARGOCD_PASSWORD
$BcryptHash   = ($BcryptOutput | Select-Object -Last 1).Trim()
$EncodedHash  = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($BcryptHash))
$EncodedMtime = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes((Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")))
$PatchJson    = "{`"data`":{`"admin.password`":`"$EncodedHash`",`"admin.passwordMtime`":`"$EncodedMtime`"}}"
$PatchFile    = Join-Path $ManifestsDir "argocd-secret-patch.json"
Set-Content -Path $PatchFile -Value $PatchJson -Encoding Ascii
kubectl patch secret argocd-secret -n argocd --type merge --patch-file $PatchFile | Out-Null
Remove-Item $PatchFile -Force -ErrorAction SilentlyContinue
kubectl delete secret argocd-initial-admin-secret -n argocd --ignore-not-found | Out-Null
kubectl rollout restart deploy/argocd-server -n argocd | Out-Null
kubectl rollout status deploy/argocd-server -n argocd --timeout=120s
Write-Step "Argo CD siap di http://$env:HOST_ARGOCD."

# ==============================================================================
# PHASE 6: Konfigurasi Hosts Windows, Verifikasi Pod & Ringkasan Akses
# ==============================================================================
Write-Phase "PHASE 6: Konfigurasi Hosts Lokal & Verifikasi Pod"

$HostsFile = "C:\Windows\System32\drivers\etc\hosts"
$AllDomains = @($env:HOST_THANOS, $env:HOST_GRAFANA, $env:HOST_MINIO, $env:HOST_ARGOCD)
$HostsContent = Get-Content $HostsFile -Raw
$MissingDomains = $AllDomains | Where-Object { $HostsContent -notmatch [regex]::Escape($_) }

if ($MissingDomains.Count -gt 0) {
    $HostsEntry = "127.0.0.1 $($MissingDomains -join ' ')"
    try {
        Add-Content -Path $HostsFile -Value "`n$HostsEntry" -ErrorAction Stop
        ipconfig /flushdns | Out-Null
        Write-Step "Berhasil menambahkan '$HostsEntry' ke file hosts Windows."
    } catch {
        Write-Host "[!] Gagal menulis ke $HostsFile (butuh Administrator). Jalankan manual di PowerShell Admin:" -ForegroundColor Yellow
        Write-Host "    Add-Content -Path `"$HostsFile`" -Value `"`n$HostsEntry`"" -ForegroundColor White
    }
} else {
    Write-Step "Entri domain lokal sudah terdaftar di file hosts Windows."
}

kubectl get pods -n $env:NAMESPACE
kubectl get pods -n argocd
kubectl get ingress -A

$GrafanaPassBytes = [System.Convert]::FromBase64String((kubectl get secret -n $env:NAMESPACE "$env:RELEASE_PROM-grafana" -o jsonpath="{.data.admin-password}"))
$GrafanaPass = [System.Text.Encoding]::UTF8.GetString($GrafanaPassBytes)

Write-Host "`nSetup Lab Monitoring & Argo CD Selesai! Akses langsung via Browser:" -ForegroundColor Green
Write-Host "1. Thanos Query UI : http://$env:HOST_THANOS"
Write-Host "2. Grafana UI      : http://$env:HOST_GRAFANA (User: admin | Pass: $GrafanaPass)"
Write-Host "3. MinIO Console   : http://$env:HOST_MINIO (User: $env:MINIO_ROOT_USER | Pass: $env:MINIO_ROOT_PASSWORD)"
Write-Host "4. Argo CD UI      : http://$env:HOST_ARGOCD (User: admin | Pass: $env:ARGOCD_PASSWORD)"
Write-Host "`nURL Data Source Prometheus di Grafana: http://$env:RELEASE_THANOS-query.$env:NAMESPACE.svc.cluster.local:9090" -ForegroundColor Cyan