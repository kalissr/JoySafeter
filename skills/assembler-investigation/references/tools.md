# Investigation Tools
- investigation_pipeline(queue_file, dry_run=False): Dispatch queue items to hunter scripts.
  Hunter mapping: xss-hunter→test-xss-trigger.sh, sqli-hunter→verify-sql-injection.js, cors-hunter→verify-web-common.sh, secrets-hunter→verify-infoleak.sh
