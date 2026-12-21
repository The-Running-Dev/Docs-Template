import React from 'react';
import { FilterOption } from '../../../../shared/types/project-types';

export interface DateFiltersProps {
  dateOptions: FilterOption[];
  selectedDateRange: string;
  onDateChange: (range: string) => void;
  searchTerm: string;
}

export function DateFilters({
  dateOptions,
  selectedDateRange,
  onDateChange,
  searchTerm
}: DateFiltersProps): React.ReactElement {
  // "Most Recent" is omitted when it would be empty, so a stale selection
  // that matches no option is shown as All Time (which is what is rendered).
  const effectiveRange = dateOptions.some((o) => o.key === selectedDateRange)
    ? selectedDateRange
    : 'all-dates';

  return (
    <div className="filterGroup">
      <div className="filterButtons">
        {dateOptions.map((option) => (
          <button
            key={option.key}
            onClick={searchTerm ? undefined : () => onDateChange(option.key)}
            disabled={!!searchTerm}
            className={`filterButton ${
              searchTerm
                ? 'disabled'
                : effectiveRange === option.key
                  ? 'active'
                  : ''
            }`}
          >
            {option.label}
          </button>
        ))}
      </div>
    </div>
  );
}
