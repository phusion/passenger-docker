#!/bin/bash
set -e
source /pd_build/buildconfig

RVM_ID=$(basename "$0" | sed 's/.sh$//')

run minimal_apt_get_install openjdk-21-jre-headless
run dpkg-reconfigure ca-certificates-java

header "Installing $RVM_ID"
# Maven Central (repo1.maven.org) rate-limits GitHub Actions runners with HTTP 429,
# which makes rvm fail to find the JRuby binary and fall back to a source build that
# also fails. Use Google's mirror of Maven Central for the JRuby binary downloads instead.
MAVEN_MIRROR=https://maven-central.storage-download.googleapis.com
if ! grep -q '^rvm_remote_server_url1=' /usr/local/rvm/user/db 2>/dev/null; then
	run mkdir -p /usr/local/rvm/user
	echo "rvm_remote_server_url1=$MAVEN_MIRROR" >> /usr/local/rvm/user/db
	echo "jruby_url=$MAVEN_MIRROR/maven2/org/jruby/jruby-dist" >> /usr/local/rvm/user/db
fi
run /usr/local/rvm/bin/rvm install $RVM_ID || ( cat /usr/local/rvm/log/*${RVM_ID}*/*.log && false )
run /usr/local/rvm/bin/rvm-exec $RVM_ID@global gem install $DEFAULT_RUBY_GEMS --no-document
run create_rvm_wrapper_script jruby10.0 $RVM_ID ruby
run create_rvm_wrapper_script jruby $RVM_ID ruby
# Make passenger_system_ruby work.
run create_rvm_wrapper_script ruby3.4 $RVM_ID ruby
run /pd_build/ruby_support/install_ruby_utils.sh
run /pd_build/ruby_support/finalize.sh
