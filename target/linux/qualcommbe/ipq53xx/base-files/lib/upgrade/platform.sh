REQUIRE_IMAGE_METADATA=1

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
		CI_UBIPART="rootfs"
		nand_do_upgrade "$1"
		;;
	*)
		echo "Sysupgrade is not supported on your board yet."
		return 1
		;;
	esac
}
