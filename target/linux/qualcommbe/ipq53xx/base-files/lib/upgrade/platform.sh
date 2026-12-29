REQUIRE_IMAGE_METADATA=1
RAMFS_COPY_BIN='fitblk fit_check_sign'

platform_check_image() {
	[ "$#" -gt 1 ] && return 1

	case "$(board_name)" in
	xiaomi,be6500)
		return 0
		;;
	*)
		echo "Sysupgrade is not supported on your board yet."
		return 1
		;;
	esac
}

platform_do_upgrade() {
	case "$(board_name)" in
	xiaomi,be6500)
		# Stock SMEM layout names the UBI bank "rootfs" (dual A/B);
		# nand_do_upgrade would otherwise default to "ubi".
		CI_UBIPART="rootfs"
		nand_do_upgrade "$1"
		;;
	*)
		echo "Sysupgrade is not supported on your board yet."
		return 1
		;;
	esac
}
