% Run this script from MATLAB. No results are hard-coded.
% The script saves figures, complete Newton logs, and workspace data.
codeDir = fileparts(mfilename('fullpath'));
reportDir = fileparts(codeDir);
addpath(codeDir);
figureDir = fullfile(reportDir,'figures');
logDir = fullfile(reportDir,'logs');
if ~exist(figureDir,'dir'), mkdir(figureDir); end
if ~exist(logDir,'dir'), mkdir(logDir); end
f = @(t,y) y.^2.*(1-y);
dfdy = @(t,y) 2*y-3*y.^2;
a = 0; b = 2000; alpha = 0.9;
maxiter = 20; tol = 1e-12;

% Problem 3(b): approximately 10 percent below/above the predicted count.
Npred = ceil((b-a)/2.7853);
Nrk = [floor(0.9*Npred), ceil(1.1*Npred)];
tRK = cell(1,2); wRK = cell(1,2);
figRK = figure;
hold on
for j = 1:2
    [tRK{j},wRK{j}] = rk4(f,a,b,alpha,Nrk(j));
    plot(tRK{j},wRK{j},'DisplayName',sprintf('RK4, N = %d',Nrk(j)));
    fprintf('RK4: N=%d, h=%.16g, w(end)=%.16g\n', ...
        Nrk(j),(b-a)/Nrk(j),wRK{j}(end));
end
xlabel('t'); ylabel('w(t)'); title('RK4 comparison');
legend('show','Location','best'); grid on; hold off
print(figRK,fullfile(figureDir,'rk4_comparison.pdf'),'-dpdf','-bestfit');
% If scales hide behavior near 1, add a clearly labeled zoomed plot.
% Keep the full-range comparison so that instability is still visible.

% Problem 3(d): backward Euler, including complete Newton output.
Nbe = [1,5,10];
tBE = cell(1,3); wBE = cell(1,3);
figBE = figure;
hold on
for j = 1:3
    logPath = fullfile(logDir,sprintf('newton_N%d.txt',Nbe(j)));
    % Start with an empty log when rerunning the experiment.
    fid = fopen(logPath,'w');
    if fid == -1, error('Cannot open Newton log: %s',logPath); end
    fclose(fid);
    diary(logPath);
    try
        [tBE{j},wBE{j}] = backeuler(f,dfdy,a,b,alpha,Nbe(j),maxiter,tol);
        fprintf('Backward Euler: N=%d, h=%.16g, w(end)=%.16g\n', ...
            Nbe(j),(b-a)/Nbe(j),wBE{j}(end));
    catch err
        fprintf('Solver failure: %s\n',err.message);
        diary off
        rethrow(err)
    end
    diary off
    plot(tBE{j},wBE{j},'-o', ...
        'DisplayName',sprintf('Backward Euler, N = %d',Nbe(j)));
end
xlabel('t'); ylabel('w(t)'); title('Backward Euler comparison');
legend('show','Location','best'); grid on; hold off
print(figBE,fullfile(figureDir,'backward_euler_comparison.pdf'),'-dpdf','-bestfit');
save(fullfile(reportDir,'experiment_data.mat'), ...
    'Npred','Nrk','tRK','wRK','Nbe','tBE','wBE','maxiter','tol');
