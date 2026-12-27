<p align="center"><img src="../docs/banner.svg" alt="Sepsis Atlas" width="100%"></p>

<p align="center"><img src="https://img.shields.io/badge/Python-3776AB?style=for-the-badge&logo=python&logoColor=white" alt="Python"> <img src="https://img.shields.io/badge/FastAPI-009688?style=for-the-badge&logo=fastapi&logoColor=white" alt="FastAPI"> <img src="https://img.shields.io/badge/Neo4j-4581C3?style=for-the-badge&logo=neo4j&logoColor=white" alt="Neo4j"> <img src="https://img.shields.io/badge/LangGraph-1C3C3C?style=for-the-badge" alt="LangGraph"></p>

## At a glance

```mermaid
flowchart TB
n0["Research papers"] --> n1["Parse and translate"]
n1["Parse and translate"] --> n2["LLM extraction"]
n2["LLM extraction"] --> n3["Verification"]
n3["Verification"] --> n4["Database and knowledge graph"]
n4["Database and knowledge graph"] --> n5["API with ranked predictors"]
classDef s fill:#eef2ff,stroke:#6366f1,stroke-width:2px,color:#111827
class n0,n1,n2,n3,n4,n5 s
```

