![Docker](https://img.shields.io/badge/Docker-Desktop-2496ED?logo=docker)
![Kubernetes](https://img.shields.io/badge/Kubernetes-GitOps-blue?logo=kubernetes)
![ArgoCD](https://img.shields.io/badge/ArgoCD-CD-orange?logo=argo)
![Prometheus](https://img.shields.io/badge/Prometheus-Monitoring-E6522C?logo=prometheus)
![Thanos](https://img.shields.io/badge/Thanos-HA_Metrics-7B42BC?logo=prometheus)
![Grafana](https://img.shields.io/badge/Grafana-Dashboard-F46800?logo=grafana)
![MinIO](https://img.shields.io/badge/MinIO-Object_Storage-C72E49?logo=minio)
[![LinkedIn](https://img.shields.io/badge/Connect-LinkedIn-0A66C2?logo=linkedin)](https://www.linkedin.com/in/dedimohammadkurnia/)

# Thanos, Prometheus Observability & Argo CD Lab (Docker Desktop Kubernetes)

A fully automated local lab environment built with PowerShell to simulate a production-grade observability and GitOps stack powered by **Prometheus**, **Thanos**, **MinIO (S3-Compatible Object Storage)**, **Grafana**, and **Argo CD** running on **Docker Desktop Built-in Kubernetes** with **Ingress-Nginx** (`.local`) routing.

---

## System Architecture

```text
                        ┌─────────────────────────┐
                        │         Grafana         │
                        │   (Unified Dashboard)   │
                        └────────────┬────────────┘
                                     │ PromQL (HTTP)
                                     ▼
                        ┌─────────────────────────┐
                        │      Thanos Query       │
                        │ (Deduplication & Merge) │
                        └─────┬─────────────┬─────┘
                   gRPC       │             │       gRPC
          ┌───────────────────┘             └───────────────────┐
          ▼                                                     ▼
┌───────────────────┐  ┌───────────────────┐          ┌───────────────────┐
│   Prometheus-0    │  │   Prometheus-1    │          │   Thanos Store    │
│ + Thanos Sidecar  │  │ + Thanos Sidecar  │          │      Gateway      │
└─────────┬─────────┘  └─────────┬─────────┘          └─────────┬─────────┘
          │ Upload TSDB          │ Upload TSDB                  │ Read Blocks
          └──────────────────────┼──────────────────────────────┘
                                 ▼
                   ┌───────────────────────────┐
                   │   MinIO Object Storage    │◄──── Thanos Compactor
                   │     (Bucket: thanos)      │      (Downsampling & Retention)
                   └───────────────────────────┘
```

### Deployed Components
* **Ingress-Nginx Controller:** Centralized HTTP entry point that routes all `.local` domains directly to their respective services.
* **Kube-Prometheus Stack (`kube-prom`):** Runs Prometheus alongside the **Thanos Sidecar** to expose real-time metrics via gRPC and upload TSDB blocks to Object Storage.
* **Thanos Query (`thanos-query`):** Unified PromQL query gateway that aggregates and merges real-time metrics from Sidecars with historical blocks from the Store Gateway.
* **Thanos Store Gateway:** Reads and serves historical metric blocks from the MinIO bucket (`thanos-data`) to Thanos Query.
* **Thanos Compactor:** Performs block compaction and downsampling (5m & 1h resolutions) on long-term metrics stored in MinIO.
* **MinIO:** Local S3-compatible object storage (`bucket: thanos-data`) automatically initialized via a Kubernetes Job.
* **Grafana:** Centralized metric visualization dashboard with its admin password automatically synced from `.env`.
* **Argo CD:** Lightweight GitOps continuous delivery controller (`dex`, `notifications`, and `applicationSet` disabled to conserve RAM) with its admin password synced from `.env`.

---

## System Prerequisites

Ensure the following tools are installed and available in your Windows `PATH`:
* **Docker Desktop** (Engine running with built-in **Kubernetes** enabled)
* **kubectl**
* **Helm v3+**
* **PowerShell 5.1** or **PowerShell 7+** (recommended to run as **Administrator** for automatic Windows `hosts` file updates)

Recommended minimum resource allocation for Docker Desktop / WSL2: **4 vCPU** and **6 GB RAM**.

---

## Directory Structure

```text
thanos-ha/
├── .env                            # Configuration variables for cluster, MinIO, Grafana, Thanos & Argo CD
├── install.ps1                     # 6-phase automated deployment script (env-synced & anti-stuck)
├── README.md                       # Project documentation
└── manifests/                      # Auto-generated during install.ps1 execution
    ├── minio-stack.yaml            # MinIO Deployment, Service & bucket initialization Job
    ├── thanos-objstore-secret.yaml # S3 object storage endpoint Secret for Thanos
    ├── prom-values.yaml            # Helm values for kube-prometheus-stack
    ├── thanos-values.yaml          # Helm values for bitnami/thanos
    ├── monitoring-ingress.yaml     # Ingress rules for thanos.local, grafana.local & minio.local
    ├── argocd-values.yaml          # Lightweight Helm values for argo-cd
    └── argocd-ingress.yaml         # Ingress rules for argocd.local
```

---

## Getting Started

1. **Configure Environment Variables**
   Customize local domains, credentials, or resource limits in the `.env` file located at the project root:
   ```env
   # Local Hosts
   HOST_ARGOCD=argocd.local
   HOST_GRAFANA=grafana.local
   HOST_THANOS=thanos.local
   HOST_MINIO=minio.local

   # ArgoCD
   ARGOCD_USER=admin
   ARGOCD_PASSWORD=P4ssw0rdArgoCD

   # Kubernetes & Helm Releases
   KUBE_CONTEXT=docker-desktop
   NAMESPACE=monitoring
   RELEASE_MINIO=minio
   RELEASE_PROM=kube-prom
   RELEASE_THANOS=thanos

   # MinIO & Grafana
   MINIO_ROOT_USER=admin
   MINIO_ROOT_PASSWORD=P4ssw0rdMinIO
   MINIO_BUCKET=thanos-data
   GRAFANA_USER=admin
   GRAFANA_PASSWORD=P4ssw0rdGrafana

   # Prometheus & Thanos
   PROM_REPLICAS=1
   PROM_RETENTION=2h
   PROM_CPU_REQUEST=200m
   PROM_MEM_REQUEST=512Mi
   PROM_CPU_LIMIT=1000m
   PROM_MEM_LIMIT=1536Mi
   THANOS_STORE_PERSISTENCE=false
   THANOS_COMPACTOR_PERSISTENCE=false
   ```

2. **Run the Deployment Script**
   Open **PowerShell (Run as Administrator)** in the `thanos-ha` directory and execute:
   ```powershell
   Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
   .\install.ps1
   ```
   The script executes **6 sequential phases**:
   * **Phase 0:** Loads `.env`, normalizes variables, and validates CLI tools (`docker`, `kubectl`, `helm`).
   * **Phase 1:** Verifies Kubernetes API readiness (`docker-desktop`) and creates the `ingress-nginx`, `monitoring`, and `argocd` namespaces.
   * **Phase 2:** Generates all Kubernetes manifests and Helm values inside `manifests/`.
   * **Phase 3:** Updates Helm repositories and installs the `ingress-nginx` controller.
   * **Phase 4:** Deploys MinIO, creates the `thanos-objstore-config` Secret, and runs the bucket creation Job (`thanos-data`).
   * **Phase 5:** Deploys `kube-prometheus-stack`, `thanos`, `argo-cd` (including admin password synchronization), and all Ingress rules.
   * **Phase 6:** Registers `.local` domains into `C:\Windows\System32\drivers\etc\hosts` and outputs pod health status.

3. **Verify Pod & Ingress Status**
   ```powershell
   kubectl get pods -n monitoring
   kubectl get pods -n argocd
   kubectl get ingress -A
   ```

---

## Web Interfaces & Exploration

All services are immediately accessible via your browser through Ingress local domains:

| Service | Local URL | Default Credentials (`.env`) | Description |
| :--- | :--- | :--- | :--- |
| **Thanos Query UI** | `http://thanos.local` | - | PromQL query interface & gRPC Stores status |
| **Grafana UI** | `http://grafana.local` | User: `admin` / Pass: `P4ssw0rdGrafana` | Metric visualization & dashboards |
| **MinIO Console** | `http://minio.local` | User: `admin` / Pass: `P4ssw0rdMinIO` | S3 object storage browser (`thanos-data`) |
| **Argo CD UI** | `http://argocd.local` | User: `admin` / Pass: `P4ssw0rdArgoCD` | GitOps Continuous Delivery dashboard |

### Recommended Exploration Scenarios
1. **Verify gRPC Store Connections:** Open Thanos Query UI (`http://thanos.local/stores`) to confirm that both **Sidecar** and **Store** endpoints are registered and healthy (`UP`).
2. **Configure Grafana Data Source:** In Grafana (`http://grafana.local`), add a **Prometheus** data source pointing to the internal cluster service URL:
   `http://thanos-query.monitoring.svc.cluster.local:9090`
3. **Inspect TSDB Block Uploads:** After the cluster runs past Prometheus's default **2-hour** block compaction window, open MinIO Console (`http://minio.local`) and inspect the uploaded ULID block folders inside the `thanos-data` bucket.

---

## Cleanup

To completely remove all Helm releases, namespaces, and generated manifests once you finish experimenting:

```powershell
helm uninstall thanos kube-prom -n monitoring
helm uninstall argocd -n argocd
helm uninstall ingress-nginx -n ingress-nginx
kubectl delete namespace monitoring argocd ingress-nginx
Remove-Item -Recurse -Force .\manifests
```