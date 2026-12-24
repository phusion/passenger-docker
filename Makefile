SHELL := /bin/bash

ifeq ($(GITHUB_ACTIONS),true)
REGISTRY = ghcr.io
else
REGISTRY ?= docker.io
endif

NAME ?= $(REGISTRY)/phusion/passenger
VERSION ?= 3.2.7

# where publish_% copies images from and to
PUBLISH_FROM ?= ghcr.io/phusion/passenger
PUBLISH_TO ?= docker.io/phusion/passenger

# Pushing to the official repositories is meant to happen in CI, so push_%, publish_% and release_%
# refuse to do that from anywhere else. So does pull_%, which downloads the images only to push them again.
# Set ALLOW_MANUAL=1 to bypass. Your own repositories are not affected.
ALLOW_MANUAL ?= 0
OFFICIAL_REPOS := phusion/passenger docker.io/phusion/passenger ghcr.io/phusion/passenger

# NAME and/or VERSION can be overriden during build if you are building locally to push to your own repository
# example:
#   login to your ECR repo, then
#   NAME="YOURID.dkr.ecr.us-west-2.amazonaws.com/passenger" VERSION=2.5.1.4 BUILD_ARM64=0 make -j1 build_ruby34 push_ruby34
#     This will build and push YOURID.dkr.ecr.us-west-2.amazonaws.com/passenger-ruby34:2.5.1.4-amd64
#     and YOURID.dkr.ecr.us-west-2.amazonaws.com/passenger-ruby34:2.5.1.4:latest-amd64

# Extra flags for docker build, usable via environment variable.
# Example: `export EXTRA_BUILD_FLAGS=--no-cache; make build_all`
EXTRA_BUILD_FLAGS?=

# Allow conditionally building multiple architectures
# example: BUILD_ARM64=0 make build_customizable ; only builds amd64 image
# defaults to building all specified images for both amd64 and arm64
ifeq ($(BUILD_AMD64),0)
_build_amd64 := 0
else
_build_amd64 := 1
endif

ifeq ($(BUILD_ARM64),0)
_build_arm64 := 0
else
_build_arm64 := 1
endif

# test if we're running in an interactive shell (vs gh actions)
INTERACTIVE:=$(shell [ -t 0 ] && echo 1)

.PHONY: all build_base build_all tag_latest push publish release version images labels clean clean_images require_ci_pull require_ci_push require_ci_publish

FORCE:

define MANUAL_WARNING
WARNING: $(1)

Images are now published by GitHub Actions. To publish version $(VERSION):
  1. Merge to master, and wait for the main.yml workflow to build and push the images to ghcr.io.
  2. On that master commit, with a clean working tree, run: make release
     This pushes the tag rel-$(VERSION), which triggers publish.yml to copy the images to Docker Hub.

To bypass this check and run it manually anyway, log in to the registries and add ALLOW_MANUAL=1:
  make $(or $(MAKECMDGOALS),$@) ALLOW_MANUAL=1
endef
export MANUAL_WARNING_PUSH = $(call MANUAL_WARNING,refusing to push to $(NAME) from outside CI.)
export MANUAL_WARNING_PUBLISH = $(call MANUAL_WARNING,refusing to push to $(PUBLISH_TO) from outside CI.)
export MANUAL_WARNING_PULL = $(call MANUAL_WARNING,refusing to pull images from ghcr.io: publishing no longer needs a local copy.)

# $(1): destination repository, $(2): name of the environment variable holding the warning
define require_ci
	@if [ "$(GITHUB_ACTIONS)" != true ] && [ "$(ALLOW_MANUAL)" != 1 ] && [ -n "$(filter $(OFFICIAL_REPOS),$(1))" ]; then \
	    echo "$$$(2)" >&2; exit 1; \
	fi
endef

require_ci_pull:
	$(call require_ci,$(NAME),MANUAL_WARNING_PULL)

require_ci_push:
	$(call require_ci,$(NAME),MANUAL_WARNING_PUSH)

require_ci_publish:
	$(call require_ci,$(PUBLISH_TO),MANUAL_WARNING_PUBLISH)

# when adding a cRuby image, also update image/nginx-passenger.sh and image/ruby_support/finalize.sh
SPECIAL_IMAGES := customizable full
CRUBY_IMAGES := ruby33 ruby34 ruby40
PYTHON_IMAGES := python311 python312 python313 python314 python315
MISC_IMAGES := jruby94 jruby100 nodejs

ALL_IMAGES := $(SPECIAL_IMAGES) $(MISC_IMAGES) $(CRUBY_IMAGES) $(PYTHON_IMAGES)

all: build_all

# waits are to ensure that we only compile each version of ruby once per arch even if running in parallel
build_all: \
	build_customizable \
	.WAIT \
	$(foreach image, $(CRUBY_IMAGES), build_${image}) \
	.WAIT \
	$(foreach image, $(MISC_IMAGES), build_${image}) \
	.WAIT \
	$(foreach image, $(PYTHON_IMAGES), build_${image}) \
	build_full

build_base:
	rm -rf base_image
	cp -pR image base_image
ifeq ($(_build_amd64),1)
	docker rmi $(NAME)-base:latest-amd64 || true
	docker buildx build --progress=plain --platform linux/amd64 $(EXTRA_BUILD_FLAGS) --build-arg ARCH=amd64 -t $(NAME)-base:latest-amd64 -f image/Dockerfile.base base_image --no-cache --load
endif
ifeq ($(_build_arm64),1)
	docker rmi $(NAME)-base:latest-arm64 || true
	docker buildx build --progress=plain --platform linux/arm64 $(EXTRA_BUILD_FLAGS) --build-arg ARCH=arm64 -t $(NAME)-base:latest-arm64 -f image/Dockerfile.base base_image --no-cache --load
endif
	rm -rf base_image

export_base:
ifeq ($(_build_amd64),1)
	docker save $(NAME)-base:latest-amd64 | gzip > passenger-base-amd64.tar.gz
endif
ifeq ($(_build_arm64),1)
	docker save $(NAME)-base:latest-arm64 | gzip > passenger-base-arm64.tar.gz
endif

build_%:
ifeq ($(INTERACTIVE),1)
build_%: build_base
endif
	rm -rf $*_image
	cp -pR image $*_image
	@if [ "${*}" != "full" ] && [ "${*}" != "customizable" ]; then \
	    echo "${*}=1" >> ${*}_image/buildconfig; \
	fi
	@if [ "${*}" == "full" ]; then \
	    for i in ${CRUBY_IMAGES}; do echo "$${i}=1" >> ${*}_image/buildconfig; done; \
	    for i in ${MISC_IMAGES}; do echo "$${i}=1" >> ${*}_image/buildconfig; done; \
	    echo python312=1 >> ${*}_image/buildconfig; \
	    echo redis=1 >> ${*}_image/buildconfig; \
	    echo memcached=1 >> ${*}_image/buildconfig; \
	fi
	@if [ "${*}" != "customizable" ]; then \
	    echo final=1 >> ${*}_image/buildconfig; \
	fi
ifeq ($(_build_amd64),1)
	docker buildx build --progress=plain --platform linux/amd64 $(EXTRA_BUILD_FLAGS) --build-arg NAME=$(NAME) --build-arg ARCH=amd64 -t $(NAME)-$*:$(VERSION)-amd64 --rm $*_image --load
endif
ifeq ($(_build_arm64),1)
	docker buildx build --progress=plain --platform linux/arm64 $(EXTRA_BUILD_FLAGS) --build-arg NAME=$(NAME) --build-arg ARCH=arm64 -t $(NAME)-$*:$(VERSION)-arm64 --rm $*_image --load
endif

labels: $(foreach image, $(ALL_IMAGES), label_${image})

label_%: FORCE
ifeq ($(_build_amd64),1)
	@echo $(NAME)-$*:$(VERSION)-amd64 $(NAME)-$*:latest-amd64
endif
ifeq ($(_build_arm64),1)
	@echo $(NAME)-$*:$(VERSION)-arm64 $(NAME)-$*:latest-arm64
endif

pull: $(foreach image, $(ALL_IMAGES), pull_${image})

pull_%: require_ci_pull FORCE
ifeq ($(_build_amd64),1)
	docker pull --platform linux/amd64 ghcr.io/phusion/passenger-$*:$(VERSION)-amd64
	docker tag  ghcr.io/phusion/passenger-$*:$(VERSION)-amd64 $(NAME)-$*:$(VERSION)-amd64
endif
ifeq ($(_build_arm64),1)
	docker pull --platform linux/arm64 ghcr.io/phusion/passenger-$*:$(VERSION)-arm64
	docker tag  ghcr.io/phusion/passenger-$*:$(VERSION)-arm64 $(NAME)-$*:$(VERSION)-arm64
endif

tag_latest: $(foreach image, $(ALL_IMAGES), tag_latest_${image})

tag_latest_%: FORCE
ifeq ($(_build_amd64),1)
	docker tag $(NAME)-$*:$(VERSION)-amd64 $(NAME)-$*:latest-amd64
endif
ifeq ($(_build_arm64),1)
	docker tag $(NAME)-$*:$(VERSION)-arm64 $(NAME)-$*:latest-arm64
endif

check: $(foreach image, $(ALL_IMAGES), check_${image})

check_%: FORCE
ifeq ($(_build_amd64),1)
	@ ! DOCKER_CLI_EXPERIMENTAL=enabled docker manifest inspect $(NAME)-$*:$(VERSION)-amd64 >/dev/null 2>/dev/null
endif
ifeq ($(_build_arm64),1)
	@ ! DOCKER_CLI_EXPERIMENTAL=enabled docker manifest inspect $(NAME)-$*:$(VERSION)-arm64 >/dev/null 2>/dev/null
endif

push: $(foreach image, $(ALL_IMAGES), push_${image})

push_%: require_ci_push FORCE
ifeq ($(REGISTRY),docker.io)
push_%: require_ci_push check_%
endif
ifeq ($(_build_amd64),1)
	docker push --platform linux/amd64 $(NAME)-$*:latest-amd64
	if [ base != $* ]; then docker push $(NAME)-$*:$(VERSION)-amd64; fi
endif
ifeq ($(_build_arm64),1)
	docker push --platform linux/arm64 $(NAME)-$*:latest-arm64
	if [ base != $* ]; then docker push $(NAME)-$*:$(VERSION)-arm64; fi
endif

# Pushing the tag triggers .github/workflows/publish.yml, which copies the images to Docker Hub.
# Run this on the master commit that CI built, before bumping VERSION.
release:
	@test -z "$$(git status --porcelain)" || { echo "Working tree is not clean, commit and let CI build it first" >&2; exit 1; }
	git tag "rel-$(VERSION)"
	git push origin "rel-$(VERSION)"

version:
	@echo $(VERSION)

images:
	@echo $(ALL_IMAGES)

publish: $(foreach image, $(ALL_IMAGES), publish_${image})

# Copies the images from PUBLISH_FROM to PUBLISH_TO without changing their digests.
# The $(VERSION) tag is created last, so it marks a complete publish: if it exists we refuse to
# overwrite it, and if a publish fails halfway it can simply be run again.
publish_%: require_ci_publish FORCE
	@out="$$(docker buildx imagetools inspect $(PUBLISH_TO)-$*:$(VERSION) 2>&1)"; status=$$?; \
	if [ $$status -eq 0 ]; then \
	    echo "$(PUBLISH_TO)-$*:$(VERSION) already exists, refusing to overwrite it" >&2; exit 1; \
	elif [[ "$$out" != *"not found"* ]]; then \
	    echo "Could not check for $(PUBLISH_TO)-$*:$(VERSION): $$out" >&2; exit 1; \
	fi
	docker buildx imagetools create --prefer-index=false --tag $(PUBLISH_TO)-$*:$(VERSION)-amd64 --tag $(PUBLISH_TO)-$*:latest-amd64 $(PUBLISH_FROM)-$*:$(VERSION)-amd64
	docker buildx imagetools create --prefer-index=false --tag $(PUBLISH_TO)-$*:$(VERSION)-arm64 --tag $(PUBLISH_TO)-$*:latest-arm64 $(PUBLISH_FROM)-$*:$(VERSION)-arm64
	docker buildx imagetools create --tag $(PUBLISH_TO)-$*:latest     $(PUBLISH_TO)-$*:$(VERSION)-amd64 $(PUBLISH_TO)-$*:$(VERSION)-arm64
	docker buildx imagetools create --tag $(PUBLISH_TO)-$*:$(VERSION) $(PUBLISH_TO)-$*:$(VERSION)-amd64 $(PUBLISH_TO)-$*:$(VERSION)-arm64

release_%: require_ci_push
	docker buildx imagetools create --tag $(NAME)-$*:$(VERSION) $(NAME)-$*:$(VERSION)-amd64 $(NAME)-$*:$(VERSION)-arm64
	docker buildx imagetools create --tag $(NAME)-$*:latest     $(NAME)-$*:latest-amd64     $(NAME)-$*:latest-arm64

clean:
	rm -rf *_image

clean_images: $(foreach image, $(ALL_IMAGES), clean_image_${image}) FORCE
	docker rmi $(NAME)-base:latest-amd64 phusion/passenger-base:latest-amd64 || true
	docker rmi $(NAME)-base:latest-arm64 phusion/passenger-base:latest-arm64 || true

clean_image_%: FORCE
	docker rmi $(NAME)-$*:latest-amd64 $(NAME)-$*:$(VERSION)-amd64 || true
	docker rmi $(NAME)-$*:latest-arm64 $(NAME)-$*:$(VERSION)-arm64 || true
