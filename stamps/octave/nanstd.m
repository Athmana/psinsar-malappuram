function s = nanstd(x, opt, dim)
  % standard deviation that ignores NaN, for Octave
  if nargin < 2 || isempty(opt), opt = 0; end
  if nargin < 3, dim = find(size(x) ~= 1, 1); if isempty(dim), dim = 1; end, end
  k = isnan(x); n = sum(~k, dim);
  y = x; y(k) = 0;
  d = x - sum(y, dim) ./ n; d(k) = 0;
  s = sqrt(sum(abs(d).^2, dim) ./ max(n - 1 + opt, 1));
  s(n == 0) = NaN;
end
