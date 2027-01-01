function save(varargin)
  % MATLAB adds ".mat" to names without an extension; Octave does not. Do the same as MATLAB.
  if ~any(strcmpi(varargin, '-ascii'))
    for i = 1:numel(varargin)
      a = varargin{i};
      if ischar(a) && ~isempty(a) && a(1) ~= '-'
        [~, ~, e] = fileparts(a);
        if isempty(e), varargin{i} = [a '.mat']; end
        break
      end
    end
  end
  varargin(strcmpi(varargin, '-double')) = [];   % not an option in Octave
  for i = 1:numel(varargin)
    if ischar(varargin{i}) && ~isempty(varargin{i}) && varargin{i}(1) == '-', varargin{i} = lower(varargin{i}); end
  end
  q = cellfun(@(a) ['''' strrep(a, '''', '''''') ''''], varargin, 'UniformOutput', false);
  evalin('caller', ['builtin(''save'',' strjoin(q, ',') ');']);
end
