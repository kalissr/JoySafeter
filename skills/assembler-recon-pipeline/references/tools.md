# Recon Pipeline Tools

## Core Pipeline
- recon_pipeline(domain, options=""): Full recon pipeline. Outputs to memory/recon/{date}/{target}/.
- asset_stack(target, mode="full"): Unified asset collection (subfinder+resolve+httpx+FOFA).

## Asset Discovery
- asset_fofa(query, fields="host,ip,port,title,server"): FOFA API asset mapping.
- asset_interface_inventory(target_dir): Identify servlet/service/portal exposure.
- asset_js_endpoints(url): Extract hidden API endpoints from JavaScript.
- asset_web_scrape(url, depth=2): SPA-aware deep web scraping.
- asset_corp_discover(company_name): Discover domains associated with company.
- asset_corp_map(company_name): Company asset mapping with subsidiary filtering.

## Sync
- sync_recon_discovery(recon_dir): Sync findings to capability registry.
- apply_recon_knowledge(recon_dir): Enrich recon with promoted skills.
