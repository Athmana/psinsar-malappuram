function m = nanmean(x, dim)
  % mean that ignores NaN, for Octave
  if nargin < 2, dim = find(size(x) ~= 1, 1); if isempty(dim), dim = 1; end, end
  k = isnan(x); x(k) = 0;
  m = sum(x, dim) ./ sum(~k, dim);
end
