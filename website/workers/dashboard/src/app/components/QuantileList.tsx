import type { QuantilesBy } from "../types";
import { formatCount, formatMs } from "../lib/utils";
import { EmptyState } from "./EmptyState";

/** One row per label: p50 / p95 of a duration, and how many events it covers. */
export function QuantileList({ items, emptyMessage }: { items: QuantilesBy[]; emptyMessage: string }) {
  if (items.length === 0) {
    return <EmptyState message={emptyMessage} />;
  }
  return (
    <ul className="space-y-1.5">
      {items.map((item, i) => (
        <li key={`${item.label}-${i}`} className="flex items-baseline justify-between gap-3 font-mono text-xs">
          <span className="truncate text-ink" title={item.label}>{item.label}</span>
          <span className="whitespace-nowrap tabular-nums text-ink">
            {formatMs(item.p50)} <span className="text-muted">/ {formatMs(item.p95)} · {formatCount(item.count)}</span>
          </span>
        </li>
      ))}
    </ul>
  );
}
