# tag-device.sh와의 역할 분리: 여기 선언된 디바이스는 이 resource가 tag의 유일한 owner.
# (tailscale_device_tags는 전체 tag set을 교체함)
# 현재 개인 기기 및 서버는 user-owned(무태그)로 운영하며, OpenTofu로 관리하는 디바이스 태그는 없음.
