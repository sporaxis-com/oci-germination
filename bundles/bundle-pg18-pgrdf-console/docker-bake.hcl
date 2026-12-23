group "default" {
  targets = ["bundle-pg18-pgrdf-console"]
}

target "bundle-pg18-pgrdf-console" {
  context = "."
  dockerfile = "bundles/bundle-pg18-pgrdf-console/Dockerfile"
  tags = ["ghcr.io/sporaxis-com/ociger-pg18-pgrdf-console:dev"]
  platforms = ["linux/amd64", "linux/arm64"]
}
