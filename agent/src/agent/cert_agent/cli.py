"""Command-line interface for Praxova Certificate Discovery Agent."""

from __future__ import annotations

import argparse
import asyncio
import logging
import os
import sys

from dotenv import load_dotenv

from .runner import run_cert_agent


def setup_logging(level: str = "INFO"):
    """Configure logging."""
    logging.basicConfig(
        level=getattr(logging, level.upper()),
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        datefmt="%Y-%m-%d %H:%M:%S",
    )


def main():
    """Main CLI entry point."""
    load_dotenv()

    parser = argparse.ArgumentParser(description="Praxova Certificate Discovery Agent")

    parser.add_argument(
        "--admin-url",
        default=os.environ.get("ADMIN_PORTAL_URL", "http://localhost:5000"),
        help="Admin Portal URL (default: $ADMIN_PORTAL_URL or http://localhost:5000)",
    )

    parser.add_argument(
        "--agent-name",
        default=os.environ.get("AGENT_NAME", ""),
        required=not os.environ.get("AGENT_NAME"),
        help="Agent name (default: $AGENT_NAME)",
    )

    parser.add_argument(
        "--scan-interval",
        type=int,
        default=int(os.environ.get("SCAN_INTERVAL", "3600")),
        help="Seconds between scan cycles (default: 3600)",
    )

    parser.add_argument(
        "--heartbeat-interval",
        type=int,
        default=int(os.environ.get("HEARTBEAT_INTERVAL", "60")),
        help="Heartbeat interval in seconds (default: 60)",
    )

    parser.add_argument(
        "--log-level",
        default=os.environ.get("LOG_LEVEL", "INFO"),
        choices=["DEBUG", "INFO", "WARNING", "ERROR"],
        help="Log level (default: INFO)",
    )

    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Load configuration but don't start scanning",
    )

    args = parser.parse_args()

    setup_logging(args.log_level)
    logger = logging.getLogger(__name__)

    logger.info("Praxova Certificate Discovery Agent starting...")
    logger.info(f"  Admin Portal: {args.admin_url}")
    logger.info(f"  Agent Name: {args.agent_name}")
    logger.info(f"  Scan Interval: {args.scan_interval}s")
    logger.info(f"  Heartbeat Interval: {args.heartbeat_interval}s")

    if args.dry_run:
        logger.info("Dry run mode — configuration loaded. Exiting.")
        return 0

    try:
        asyncio.run(
            run_cert_agent(
                admin_portal_url=args.admin_url,
                agent_name=args.agent_name,
                scan_interval=args.scan_interval,
                heartbeat_interval=args.heartbeat_interval,
            )
        )
    except KeyboardInterrupt:
        logger.info("Interrupted by user")
    except Exception as e:
        logger.error(f"Cert agent failed: {e}", exc_info=True)
        return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
