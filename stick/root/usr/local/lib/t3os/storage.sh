#!/bin/bash
# Sourced by t3os-firstboot. Only allocate from the volume group that holds /.
# Leave other disks alone, even when the user chose ERASE. Another disk can have an
# ubuntu-vg of its own, from an older Ubuntu or t3os. The installer then calls the
# new group ubuntu-vg-1.
vg_gib() {
  vgs --noheadings --nosuffix --units b -o "$1" "$vg" | awk '{print int($1 / 1073741824)}'
}

make_swap() {
  local ram disk size
  ram=$(awk '/^MemTotal/ { print int($2 / 1048576 + 0.99) }' /proc/meminfo)
  disk=$(vg_gib vg_size)
  size=$((ram > 32 ? ram : 32))
  # On a small disk, /home needs the space more. The doctor has the same rule.
  ((size <= disk / 8)) || size=$((disk / 8))
  lvs "$vg/swap" &>/dev/null || lvcreate -y -n swap -L "${size}g" "$vg"
  [[ $(blkid -s TYPE -o value "/dev/$vg/swap") == swap ]] || mkswap -L swap "/dev/$vg/swap"
}

# On a retry the LV can already exist, even if the next mkfs or mount failed.
make_home() {
  lvs "$vg/home" &>/dev/null || lvcreate -y -n home -l 100%FREE "$vg"
}

# nofail keeps SSH available for repairs. Order the mounts before the
# lingering user manager, which starts Infinitary without waiting for a login.
mount_storage() {
  local source=$1 target=$2 type=$3 opts=$4
  # An unmounted directory belongs to root. A missing mount must not
  # silently start a second database.
  [[ -d $target ]] || mkdir -m 700 "$target"
  grep -Fq " $target " /etc/fstab ||
    echo "$source $target $type $opts,nofail,x-systemd.before=user@$uid.service 0 0" >>/etc/fstab
  mountpoint -q "$target" || mount "$target"
}

storage() {
  local vg tmp uid
  vg=$(lvs --noheadings -o vg_name "$(findmnt -no SOURCE /)" | tr -d ' ')
  uid=$(id -u "${user:?}")
  make_swap
  make_home
  grep -q "^/dev/$vg/swap " /etc/fstab || echo "/dev/$vg/swap none swap sw 0 0" >>/etc/fstab

  # /home is one XFS volume with no mounts between repos, worktrees and package
  # caches, because hard links do not work across mounts. Infinitary keeps its worktrees in
  # its data folder, ~/.config/infinitary, so that is here too. The copy that stays
  # on the root volume keeps SSH working if this mount fails.
  [[ $(blkid -s TYPE -o value "/dev/$vg/home") == xfs ]] || mkfs.xfs -m reflink=1 -L home "/dev/$vg/home"
  if ! mountpoint -q /home; then
    tmp=$(mktemp -d)
    mount "/dev/$vg/home" "$tmp"
    cp -a /home/. "$tmp/"
    umount "$tmp"
    rmdir "$tmp"
  fi
  mount_storage "/dev/$vg/home" /home xfs noatime
  systemctl daemon-reload
  swapon -a
}
