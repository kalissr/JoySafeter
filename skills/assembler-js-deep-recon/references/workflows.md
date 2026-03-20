# JS Deep Recon Workflows
1. js_collection: Extract <script> src URLs from page
2. endpoint_mining: Regex extract /api/, /v1/, keys, tokens from JS content
3. unauthorized_testing: curl each endpoint without auth, compare with auth
4. cookie_audit: Check HttpOnly, Secure, SameSite flags
5. csp_audit: Analyze Content-Security-Policy header
6. websocket_test: Check WS connections for sensitive data
