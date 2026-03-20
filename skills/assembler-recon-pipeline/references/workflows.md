# Recon Pipeline Workflows

## Full Pipeline
1. subdomain_enumeration: subfinder passive → subdomains.txt
2. http_probing: httpx tech_detect, title, status → alive-urls.txt
3. port_scanning: naabu top 1000 → ports.txt
4. vulnerability_scanning: nuclei critical,high → nuclei.jsonl
5. api_inventory: interface-inventory + js-endpoints → api-inventory.json
6. fofa_enrichment: asset-fofa.sh → fofa-results.json
7. report_generation: pipeline-report.md + recon-knowledge-brief.md
