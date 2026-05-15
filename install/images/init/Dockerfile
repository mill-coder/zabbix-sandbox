# Init image for the Zabbix sandbox.
#
# Builds on the Red Hat UBI minimal image so the same build can be promoted
# to an air-gapped environment (where the base image is mirrored to the
# internal artifactory).
#
# Override the FROM via build-arg or pre-publish a tagged image to your
# artifactory and set INIT_IMAGE in the .env file accordingly.
ARG BASE_IMAGE=registry.access.redhat.com/ubi9-minimal:latest
FROM ${BASE_IMAGE}

# UBI9-minimal already ships curl-minimal and bash; jq + findutils are
# what the deploy script needs on top.
RUN microdnf install -y jq findutils && microdnf clean all

