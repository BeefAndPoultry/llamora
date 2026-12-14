# can we set up zswap here? generate api key? install nvidia drivers?

%post --log=/var/log/agentic-post.log

# Delete window rules for installer
rm /etc/skel/.config/kwinrulesrc

# Delete window rules for installer
rm /etc/skel/.config/kwinrulesrc

dnf upgrade -y --refresh

# Run post-upgrade tasks outside of the dnf lock
/usr/libexec/llamora/llamora-post-upgrade.sh || true

%end
